# 6 GB VRAM Optimization Plan (RTX 3050 6 GB + Ryzen 5 5600GT + 32 GB RAM)

This document tracks the engineering roadmap, VRAM budget calculations, and A/B benchmark results for tuning `foxhound` on 6 GB VRAM NVIDIA GPUs while preserving full visual sharpness on characters and clothing.

## Target & Non-Negotiable Constraints

1. **Performance goal:** Steady 30 FPS base (~33.3 ms frame time) with smooth 60 FPS visual output via AMD FSR 3 Frame Generation (2x), minimizing VRAM mapping stalls.
2. **Visual quality rule:** Character faces, skin, and clothing must remain as sharp as `Texture loading: Auto` (no blurry stuck mipmaps or missing meshes).
3. **Safety & reversibility:** All work happens on branch `rtx3050-6gb-tuning`. Never commit game files, derived caches, or third-party SDK DLLs (`docs/asset-policy.md`).

## Baseline Hardware & VRAM Budget Audit

Measured on the target test rig:
- **CPU:** AMD Ryzen 5 5600GT (6 cores / 12 threads)
- **RAM:** 32 GB DDR4-3200 + 16–32 GB Windows page file
- **GPU:** NVIDIA GeForce RTX 3050 6 GB (`6144 MiB` FB, Resizable BAR active: `8192 MiB` BAR1)
- **WDDM Local VRAM Budget:** `5,234 MB`

### Current VRAM Allocation (`Series S` + DLSS Performance + FSR 3 2x)

| Component | Source Reference | Budget / Reservation |
| :--- | :--- | :--- |
| Texture queue cap (`room_line`) | `crates/victory-gpu/src/resource.rs` (`90%`) | `4,710 MB` (`VICTORY_ROOM_REAL` hard stop: `4,978 MB`) |
| Render targets (`targets_room_kept`) | `crates/victory-gpu/src/resource.rs` | `1,536 MB` reserved (~`1,325 MB` steady state) |
| Card buffer copies (`default_card_limits_mb`) | `crates/victory-gpu/src/shadow.rs` (`18%`) | `942 MB` reserved (`card_buffers_max_mb`) |
| DLSS + FSR 3 + Swapchain + driver overhead | Streamline / FidelityFX | ~`500–700 MB` |
| **Net VRAM left for textures** | `4710 - 1325 - 942 - ~600` | **~`1,840 MB`** |

### Baseline Run (Run 0 — Stock `foxhound` 0.8.2 + FSR 3 2x)

Measured from `foxhound-20261201-144617.log` (`Series S`, DLSS `performance`, `VICTORY_FSR_FRAMEGEN=1`, `VICTORY_LEVELS_ON_DEMAND=0`):
- **Submitting thread:** `62.6 – 63.7 ms/frame` (~15.8 FPS base)
- **Waiting for GPU (`waiting for flights`):** `31.8 – 34.8 ms/frame` (GPU `96% – 98%` busy)
- **CPU prep work (excluding GPU wait):** `~29 – 31 ms/frame` (`asking write watch`: `7.1–7.4 ms`, `refreshes`: `7.5–7.6 ms`, `lists' steps`: `12.9–13.5 ms`)
- **VRAM pressure:** `374,000+` *"card has no room for new ones"* events; `58,800` `WAIT_RESIDENT` waits totaling `32,539 ms` (longest `67.4 ms`).

## Root Causes Identified in Source Code

1. **Unmapped mipmap waste (`VICTORY_LEVELS_ON_DEMAND=0`):**
   `crates/victory-gpu/src/tiles.rs` notes that committed textures allocate VRAM for mip levels whose title memory is not even mapped yet (2.2–3.0 GB wasted across ~1,600 textures), pushing active textures into PC RAM (`L0` via `VICTORY_TEXTURES_IN_PC`) and stalling the RTX 3050 over PCIe.
2. **Blurry clothing under `VICTORY_LEVELS_ON_DEMAND=1`:**
   - Default `VICTORY_LEVELS_MIN_KB` is `1024` (1 MB), pulling medium-sized character/clothing textures into reserved tile allocation.
   - `tiles.rs` currently uses a shortcut (line 41): tiles of released mip levels are **not reclaimed** until the entire host texture is evicted, exhausting 64 MiB tile heaps on 6 GB cards.
3. **Oversized card-buffer reservation on 6 GB:**
   `shadow.rs` reserves 18% (`942 MB`) for card buffer copies (`VICTORY_CARD_BUFFERS_MB`), starving the texture pool on 6 GB budgets.
4. **Experimental Zero-Copy / Unified-style memory (`crates/victory-gpu/src/inplace.rs`):**
   Already present as `VICTORY_INPLACE` (`OpenExistingHeapFromAddress1` / `OpenExistingHeapFromFileMapping`) for private `XMemVirtualAlloc` memory (not tiled textures). Must be validated safely on the target driver using `VICTORY_INPLACE_PROBE=1` before enabling Stage 1.

## Phased Execution Plan

### Phase 0 — Diagnostic Baseline (No Rust changes yet)
- Run `scripts/bench-6gb.ps1 -Profile phase0-probe` with `VICTORY_CARD_ACCOUNTING=1` and `VICTORY_INPLACE_PROBE=1`.
- Record: exact MB breakdown of unmapped mipmaps vs active textures, actual `CARD_BYTES` usage, and whether the RTX 3050 driver supports `OpenExistingHeapFromAddress1` cleanly.

### Phase 1 — Existing Knobs A/B Testing (Zero Quality Loss Hypothesis)
- Run `scripts/bench-6gb.ps1 -Profile phase1-sharp-6gb`:
  - `VICTORY_CARD_BUFFERS_MB=512` (frees ~430 MB from buffer reservation; adjusted based on Phase 0 `CARD_BYTES`)
  - `VICTORY_LEVELS_ON_DEMAND=1` + `VICTORY_LEVELS_MIN_KB=4096` (keeps all textures under 4 MB — including most clothing/face textures — fully committed and sharp while cutting unmapped mipmap waste on huge >=4 MB textures)
  - `VICTORY_EXACT_POOL_MB=128`
- Compare logs and visual sharpness (Jason's floral shirt & faces) against Run 0.

### Phase 2 — Rust Optimizations for 6 GB VRAM (`crates/victory-gpu`)
1. **6 GB-aware budget scaling (`shadow.rs` / `resource.rs`):** Scale `default_card_limits_mb` and texture eviction thresholds specifically when `local_vram_budget <= 6 GiB`.
2. **Tile reclamation for `tiles.rs`:** Implement safe unmapping/reclamation of tile runs for mip levels the title no longer holds (resolving the `tiles.rs:41` shortcut) after flight retirement so 64 MiB tile heaps do not fill permanently.
3. **High-priority protection for small/medium textures:** Ensure `let_go_idle` (`resource.rs`) evicts large idle world textures before character/clothing textures under 6 GB pressure.

### Phase 3 — 6 GB Texture Pool Compaction, Water Pass Cut, Pre-Warming & AVX2
Run 8 (`bench6gb-phase2-unified-sections-20261202-205651.log`) achieved `room = TRUE` (`4,575 MB` vs `4,710 MB`) and nearly doubled base FPS (`14.4 FPS`), while uncovering three remaining bottlenecks:
1. **956 MB trapped in fragmented 64 MiB pool blocks (`crates/victory-gpu/src/pool.rs`):** `VICTORY_ROOM_REAL` checked raw committed bytes (`5222 + 256 > 5234`), blocking `17,374` bindless textures (neon-green cars/boats). Switching `<= 8 GiB` cards to `16 MiB` blocks, fullest-first packing (`VICTORY_POOL_PACK=1`), and `1` spare block under pressure lets blocks drain and return to D3D12.
2. **~15 ms/frame GPU cost from tiled water-light shaders (`launcher/Launcher.cs:603`):** Adding `5dc3b25986622949,6f225b641c5b0708` to `VICTORY_LEAVE_OUT` saves ~15 ms GPU time in water-heavy scenes without affecting character or clothing sharpness.
3. **Cold interiors & un-tuned CPU codegen:** `scripts/bench-6gb.ps1` now runs `victory.exe shaders` + `victory.exe warm` ahead of launch (eliminating `dropped without a host pipeline` missing walls) and sets `VICTORY_TEXSPK_PASS_MS=16`; `victory.exe` is built with `-C target-cpu=x86-64-v3` (AVX2/FMA/BMI2 for Ryzen 5 5600GT).

### Phase 4 — Evictor Deadlock Fix & Final A/B Validation (`crates/victory-gpu/src/resource.rs`)
Run 9 (`bench6gb-phase3-30fps-target-20261203-123230.log`, 40-min session) proved that Patch #1+#2+#3 eliminated the parking-lot neon-green textures, loaded interiors cleanly after pre-warming, reduced pool fragmentation (`956 MB` → `629–645 MB` across `119 × 16 MiB` blocks), saved `412 MB` via `tiles` (`40` alive), and ran `380 MB` (`81` windows) + `164 MB` (`38` sections) zero-copy with `0` errors (`avg 11.4 FPS`, `p50 12.2`, `p90 15.2`, `max 17.3`, GPU `30.8–85.9 ms` avg `50.5 ms`), while uncovering two exact bugs fixed in **Rust Patch #4**:
1. **`let_go_idle()` vs `VICTORY_ROOM_REAL` deadlock (`crates/victory-gpu/src/resource.rs`):** `let_go_idle()` subtracted `pool::texture_room()` (`645 MB` fragmented holes) so `credited` (`4,602 MB`) sat below `room_line(5,234) - 2%` (`4,616 MB`), causing `vram_keep_below` to return `600_000 ms` (zero evictions). Meanwhile `VICTORY_ROOM_REAL` checked raw `used` (`5,216 + 256 > 5,234`) and refused every new texture (`204,000` refusals, `18,300` waiting textures, `10,229` hole misses). Added `sweep_plan()` (triggers eviction against `budget - REAL_MARGIN` when `room_real` sees raw pressure) and `promotion_room()` (pauses `back_to_card()` promotions while `VICTORY_ROOM_REAL` blocks card allocations).
2. **Indoor sky-miss snow (`VICTORY_AMBIENT_SPECULAR=0`):** Disabling `VICTORY_AMBIENT_SPECULAR` exposed unoccluded sky cube-map radiance on indoor reflection miss rays. Restored `VICTORY_AMBIENT_SPECULAR=1` in the new Phase 4 profiles (`phase4-vram-unblocked` and `phase4-30fps-smooth`).

- Validate Patch #1–#4 with `phase4-vram-unblocked` (clean base) and `phase4-30fps-smooth` (with FSR 3 2x) and keep clean commits on `Mileidys10/foxhound`.

## Benchmark Log

| Run | Profile / Commit | VRAM Used / Budget | Base FPS (Overlay FSR3) | GPU Busy | Sub Thread (ms) | GPU Wait (ms) | `WAIT_RESIDENT` (ms) | Visual Sharpness |
| :--- | :--- | :---: | :---: | :---: | :---: | :---: | :---: | :--- |
| Run 0 | Stock 0.8.2 + FSR 3 (`Auto`) | ~5,234+ / 5,234 | ~15.8 | 96–98% | 62.6–63.7 | 31.8–34.8 | 32,539 | Sharp (baseline) |
| Run 1 | `phase0-probe` (`ACCOUNTING` + `INPLACE_PROBE`) | **5,494 / 5,206** (+288 over) | 11.6–12.5 (21–24) | 94–96% | 77.4–80.8 | 45.5–52.4 | 59,516 | Sharp (Jason's shirt & face 100%) |
| Run 2 | `phase1-sharp-6gb` (**REGRESSION — root cause found!**) | **6,171 / 5,175** (+996 over) | 5.9 (13–17) | 99% | 169.5 | 112.4–112.7 | N/A | **Blurry shirt + black deck planks** |
| Run 3 | `phase1b-vram-clean` (`card_buffers=384` — **REGRESSION**) | **5,232 / 5,166** (+66 over) | 5.2 (10–14) | 98–99% | 184.6–188.7 | 94.6–111.6 | 40,831 | Sharp (no black planks), 18 ms CPU snapshots |
| Run 4 | `phase1c-inplace1` (`VICTORY_INPLACE=1`, 942 MB buffers) | **5,732 / 5,234** (+498 driving) | 10.0–12+ (17 driving / smooth indoors) | 92–97% | 98.3 (`19.1` CPU prep!) | 65.3–72.7 | 50,393 | **Sharp** (`356 MB` zero-copy, 0 host errors) |
| Run 5 | `phase2-patch1-vram` (**Rust Patch #1**: `HELD_LEVELS` + `LEVELS_ON_DEMAND`) | **5,634 / 5,217** (+417 over) | 6.5 (FSR 3) | 92–96% | 120–153 (`35.4` CPU) | 83–107 | 16,796 (max `38.8 ms`) | Sharp (`HELD_LEVELS` active) |
| Run 6 | `phase2-unified-sections` (**Rust Patch #1 + #2**: `SEC_COMMIT` + `INPLACE_SECTIONS`) | **5,442 / 5,234** (+208 over) | 7.5 (FSR 3; ~20 basketball) | 94–95% | 124–139 (`33.4` CPU) | 84–99 | 13,058 | Sharp after pipeline warm-up (`88 MB` sections zero-copy) |
| Run 7 | `phase2-unified-full` (`VICTORY_INPLACE=2` + `LATE_WAIT=0`) | **4,895 / 5,234** (**UNDER!**) | ~8 (sync flush stall) | 59–61% | 50–55 (`LATE_WAIT=0` stall) | 117–122 (sync) | **1,728** (max `12.3 ms`) | Sharp; synchronous flush bottlenecks GPU |
| Run 8 | `phase2-unified-sections -NoFsrFrameGen` (**KEY FINDING**) | **4,575 / 5,234 (`room = TRUE`)** | **14.4 base** (2x base vs Run 6!) | 95–96% | **64–66 (`16.2` CPU)** | **43.4–48.0** | **11,178** | **Sharp & responsive** (`48 MB` sections + `388 MB` private zero-copy) |
| Run 9 | `phase3-30fps-target` (**Patch #1+#2+#3 + water fast + warm + AVX2**, 40-min) | **5,216 raw / 5,234** (`4,602` credited; `629–645 MB` free in `16 MiB` blocks) | **11.4 avg / 12.2 p50 / 15.2 p90** (`17.3` max) | 87–99% | `30.9` prep avg (CPU ~57–62%) | `30.8–85.9` (`50.5` avg) | `41,433` (max `55.2 ms`) | Sharp outdoors & store (`412 MB` saved in `tiles`, `544 MB` zero-copy); later house dark from `ROOM_REAL` deadlock + indoor snow (`AMBIENT_SPECULAR=0`) |
| Run 10 | `phase4-vram-unblocked` (**Patch #1–#4**, `AMBIENT_SPECULAR=1`) | *pending* | *pending* | *pending* | *pending* | *pending* | *pending* | *pending* |
| Run 11 | `phase4-30fps-smooth` (**Patch #1–#4 + FSR 3 2x**) | *pending* | *pending* | *pending* | *pending* | *pending* | *pending* | *pending* |

### Key Empirical Findings So Far

1. **`VICTORY_INPLACE_PROBE=1` PASSED 100% on RTX 3050 6 GB (driver 616.92, Win 11):**
   - `ID3D12Device13`: `true`, `OpenExistingHeapFromAddress1`: `ok` (GPU read `true`, GPU→CPU write `true`).
   - `OpenExistingHeapFromFileMapping` on committed sections: `ok` (views may unmap/reprotect freely).
   - Buffer census: `3,416` buffers (`740 MB`): `236 MB` private committed (`3,287` buffers, eligible for Stage 1/2), `219 MB` contiguous section views (`117` buffers), `284 MB` scattered.
2. **Critical bug / interaction discovered in Run 2 (`crates/victory-gpu/src/resource.rs:1345`):**
   - `held_only()` checks `VICTORY_HELD_LEVELS != "0" && !crate::tiles::wanted()`.
   - Enabling `VICTORY_LEVELS_ON_DEMAND=1` with `VICTORY_LEVELS_MIN_KB=4096` **disabled `VICTORY_HELD_LEVELS` globally**, causing `< 4 MiB` textures to allocate full unmapped mip chains (`2,791 MB` → `7,253 MB` alive, `4,244 MB` unmapped, `5,274 MB` spilled to PC RAM) while all 70 tiled textures got `0 MB` of tiles (`167 uploads left without memory` → black deck planks).
   - **Action:** Keep `VICTORY_LEVELS_ON_DEMAND=0` (so `VICTORY_HELD_LEVELS` stays active and saves ~66 GB of allocations!) while freeing ~620 MB from `card_buffers` (`942` → `384 MB`) + `exact_pool` (`256` → `128 MB`) and tightening eviction (`VICTORY_TEXTURE_KEEP=0`). In Phase 2 (Rust), we can also decouple `held_only()` from `tiles::wanted()` AND add targeted eviction/budget tuning for 6 GB cards.
