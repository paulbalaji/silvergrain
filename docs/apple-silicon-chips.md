# Mac chips from M1 to M6

Checked on 26 December 2026 against Apple's own pages. "Not published" means Apple gives no figure. Where another source fills the gap, the table names it.

**What exists.** M1, M2, M3 and M5 each came as base, Pro, Max and Ultra. M4 came as base, Pro and Max, with no Ultra. M6 exists only as the base chip. One Mac uses an iPhone chip, the MacBook Neo with A18 Pro. The evidence for the gaps is that no M4 Ultra, M6 Pro, M6 Max or M6 Ultra appears in Apple's lists of [MacBook Pro](https://support.apple.com/en-us/108052), [MacBook Air](https://support.apple.com/en-us/102869), [iMac](https://support.apple.com/en-us/108054), [Mac mini](https://support.apple.com/en-us/102852), [Mac Studio](https://support.apple.com/en-us/102231) and [Mac Pro](https://support.apple.com/en-us/102887) models.

**Core names.** Up to M4, Apple sells "performance" and "efficiency" cores. From M5 there are three names:

- M5: super and efficiency
- M5 Pro, Max and Ultra: super and performance, with no efficiency cores
- M6: super, performance and efficiency, so three kinds on one chip

The "performance" core in M5 Pro and later is a different, [new design](https://www.apple.com/newsroom/2026/03/apple-debuts-m5-pro-and-m5-max-to-supercharge-the-most-demanding-pro-workflows/). It is not the old performance core under the same name. At run time, read `hw.nperflevels` and `hw.perflevelN.name`. On an M5 Pro with macOS 27.3 these give 2 levels named `Super` and `Performance`.

## 1. Cores, GPU, bandwidth and memory

One row per variant sold in a Mac. Bandwidth is Apple's figure for the whole chip, shared by CPU, GPU and everything else.

| Chip | CPU cores | GPU cores | Bandwidth | Memory sold | Source |
|---|---|---|---|---|---|
| A18 Pro (MacBook Neo) | 6: 2 performance, 4 efficiency | 5 | 60 GB/s | 8 GB | [Neo](https://support.apple.com/en-us/126322) |
| M1, 7-core GPU | 8: 4 performance, 4 efficiency | 7 | not published [1] | 8, 16 GB | [Air](https://support.apple.com/en-us/111883), [iMac](https://support.apple.com/en-us/111895) |
| M1 | 8: 4 performance, 4 efficiency | 8 | not published [1] | 8, 16 GB | [MacBook Pro](https://support.apple.com/en-us/111893), [mini](https://support.apple.com/en-us/111894) |
| M1 Pro, 8-core CPU | 8: 6 performance, 2 efficiency | 14 | 200 GB/s | 16, 32 GB | [14-inch](https://support.apple.com/en-us/111902) |
| M1 Pro | 10: 8 performance, 2 efficiency | 14 or 16 | 200 GB/s | 16, 32 GB | [14-inch](https://support.apple.com/en-us/111902), [16-inch](https://support.apple.com/en-us/111901) |
| M1 Max | 10: 8 performance, 2 efficiency | 24 or 32 | 400 GB/s | 32, 64 GB | [16-inch](https://support.apple.com/en-us/111901), [Studio](https://support.apple.com/en-us/111900) |
| M1 Ultra | 20: 16 performance, 4 efficiency | 48 or 64 | 800 GB/s | 64, 128 GB | [Studio](https://support.apple.com/en-us/111900) |
| M2 | 8: 4 performance, 4 efficiency | 8 or 10 | 100 GB/s | 8, 16, 24 GB | [Air](https://support.apple.com/en-us/111867), [mini](https://support.apple.com/en-us/111837) |
| M2 Pro, 10-core CPU | 10: 6 performance, 4 efficiency | 16 | 200 GB/s | 16, 32 GB | [14-inch](https://support.apple.com/en-us/111340), [mini](https://support.apple.com/en-us/111837) |
| M2 Pro | 12: 8 performance, 4 efficiency | 19 | 200 GB/s | 16, 32 GB | [16-inch](https://support.apple.com/en-us/111838), [mini](https://support.apple.com/en-us/111837) |
| M2 Max | 12: 8 performance, 4 efficiency | 30 or 38 | 400 GB/s | 32, 64 GB; 96 GB with 38 GPU cores | [16-inch](https://support.apple.com/en-us/111838), [Studio](https://support.apple.com/en-us/111835) |
| M2 Ultra | 24: 16 performance, 8 efficiency | 60 or 76 | 800 GB/s | 64, 128, 192 GB | [Studio](https://support.apple.com/en-us/111835), [Mac Pro](https://support.apple.com/en-us/111343) |
| M3 | 8: 4 performance, 4 efficiency | 8 or 10 | 100 GB/s | 8, 16, 24 GB | [Air](https://support.apple.com/en-us/118551), [iMac](https://support.apple.com/en-us/117733) |
| M3 Pro, 11-core CPU | 11: 5 performance, 6 efficiency | 14 | 150 GB/s | 18, 36 GB | [14-inch](https://support.apple.com/en-us/117736) |
| M3 Pro | 12: 6 performance, 6 efficiency | 18 | 150 GB/s | 18, 36 GB | [14-inch](https://support.apple.com/en-us/117736), [16-inch](https://support.apple.com/en-us/117737) |
| M3 Max, 14-core CPU | 14: 10 performance, 4 efficiency | 30 | 300 GB/s | 36, 96 GB | [16-inch](https://support.apple.com/en-us/117737) |
| M3 Max, 16-core CPU | 16: 12 performance, 4 efficiency | 40 | 400 GB/s | 48, 64, 128 GB | [16-inch](https://support.apple.com/en-us/117737) |
| M3 Ultra, 28-core CPU | 28: 20 performance, 8 efficiency | 60 | 819 GB/s | see [2] | [Studio](https://support.apple.com/en-us/122211) |
| M3 Ultra, 32-core CPU | 32: 24 performance, 8 efficiency | 80 | 819 GB/s | see [2] | [Studio](https://support.apple.com/en-us/122211), [press release](https://www.apple.com/newsroom/2025/03/apple-reveals-m3-ultra-taking-apple-silicon-to-a-new-extreme/) |
| M4, 8-core CPU | 8: 4 performance, 4 efficiency | 8 | 120 GB/s | 16, 24 GB | [iMac, two ports](https://support.apple.com/en-us/121556) |
| M4 | 10: 4 performance, 6 efficiency | 8 or 10 | 120 GB/s | 16, 24, 32 GB | [Air](https://support.apple.com/en-us/122209), [mini](https://support.apple.com/en-us/121555) |
| M4 Pro, 12-core CPU | 12: 8 performance, 4 efficiency | 16 | 273 GB/s | 24, 48, 64 GB [3] | [mini](https://support.apple.com/en-us/121555), [14-inch](https://support.apple.com/en-us/121553) |
| M4 Pro | 14: 10 performance, 4 efficiency | 20 | 273 GB/s | 24, 48, 64 GB [3] | [mini](https://support.apple.com/en-us/121555), [16-inch](https://support.apple.com/en-us/121554) |
| M4 Max, 14-core CPU | 14: 10 performance, 4 efficiency | 32 | 410 GB/s | 36 GB | [16-inch](https://support.apple.com/en-us/121554), [Studio](https://support.apple.com/en-us/122211) |
| M4 Max, 16-core CPU | 16: 12 performance, 4 efficiency | 40 | 546 GB/s | 48, 64, 128 GB | [16-inch](https://support.apple.com/en-us/121554), [Studio](https://support.apple.com/en-us/122211) |
| M5 | 10: 4 super, 6 efficiency | 8 or 10 | 153 GB/s | 16, 24, 32 GB | [Air](https://support.apple.com/en-us/126320), [14-inch](https://support.apple.com/en-us/125405) |
| M5 Pro, 15-core CPU | 15: 5 super, 10 performance | 16 | 307 GB/s | 24, 48 GB [3] | [14-inch](https://support.apple.com/en-us/126318), [mini](https://support.apple.com/en-us/128108) |
| M5 Pro | 18: 6 super, 12 performance | 20 | 307 GB/s | 24, 48, 64 GB | [16-inch](https://support.apple.com/en-us/126319), [mini](https://support.apple.com/en-us/128108) |
| M5 Max, 32-core GPU | 18: 6 super, 12 performance | 32 | 460 GB/s | 36 GB | [16-inch](https://support.apple.com/en-us/126319), [Studio](https://support.apple.com/en-us/128107) |
| M5 Max, 40-core GPU | 18: 6 super, 12 performance | 40 | 614 GB/s | 48, 64, 128 GB | [16-inch](https://support.apple.com/en-us/126319), [Studio](https://support.apple.com/en-us/128107) |
| M5 Ultra, 30-core CPU | 30: 10 super, 20 performance | 64 | 1.2 TB/s | 96 GB | [Studio](https://support.apple.com/en-us/128107) |
| M5 Ultra, 36-core CPU | 36: 12 super, 24 performance | 80 | 1.2 TB/s | 256, 512 GB | [Studio](https://support.apple.com/en-us/128107) |
| M6, 10-core CPU | 10: 2 super, 3 performance, 5 efficiency | 10 | up to 170 GB/s [4] | 16, 24 GB | [iMac, two ports](https://support.apple.com/en-us/148298) |
| M6 | 12: 2 super, 4 performance, 6 efficiency | 12 | 153 or 170 GB/s [4] | 16, 24, 32 GB | [mini](https://support.apple.com/en-us/128108), [14-inch](https://support.apple.com/en-us/148300) |

[1] Apple only gives M1 bandwidth by comparison. M1 Max at 400 GB/s is ["nearly 6x the memory bandwidth of M1"](https://www.apple.com/newsroom/2021/10/introducing-m1-pro-and-m1-max-the-most-powerful-chips-apple-has-ever-built/), and M2 at 100 GB/s is ["50 percent more than M1"](https://www.apple.com/newsroom/2022/06/apple-unveils-m2-with-breakthrough-performance-and-capabilities/). Both fit the 68.25 GB/s in [Wikipedia's table](https://en.wikipedia.org/wiki/Apple_silicon), which is the memory type multiplied by the bus width.

[2] Sold from 96 GB up to [512 GB at launch](https://www.apple.com/newsroom/2025/03/apple-reveals-m3-ultra-taking-apple-silicon-to-a-new-extreme/). The 512 GB option was [withdrawn in March 2026](https://www.macrumors.com/2026/03/05/mac-studio-no-512gb-ram-upgrade), and Apple's [spec page](https://support.apple.com/en-us/122211) now lists 96 and 256 GB. Which core count went with which size: not checked.

[3] The Mac mini pages list these sizes for the chip as a whole and do not tie them to a core count. The 14-inch and 16-inch M4 Pro pages list 24 and 48 GB. The 14-inch M5 Pro page limits the 16-core GPU version to 24 or 48 GB.

[4] M6 bandwidth depends on memory size: 153 GB/s with 16 GB, 170 GB/s with 24 or 32 GB ([source](https://support.apple.com/en-us/148300)). A 16 GB M6 has the same bandwidth as an M5.

Not in any Mac, so left out: the 9-core CPU M5 and the 9-core GPU M2 that some tables list.

## 2. What each generation adds

These are the same for every tier in a generation.

| Generation | Metal GPU family | FP16 | BF16, I8MM | SME, SME2 | Later SME additions | AMX | LLVM name | In Zig 0.17.1 |
|---|---|---|---|---|---|---|---|---|
| M1 | Apple7 | yes | no | no | no | yes | `apple-m1` | `apple_m1` |
| M2 | Apple8 | yes | yes | no | no | yes, adds BF16 | `apple-m2` | `apple_m2` |
| M3 | Apple9 | yes | yes | no | no | yes | `apple-m3` | `apple_m3` |
| M4 | Apple9 | yes | yes | yes | no | yes | `apple-m4` | `apple_m4` |
| A18 Pro | Apple9 | yes | yes | yes | no | not found | `apple-a18`, an alias of `apple-m4` | `apple_a18` |
| M5 | Apple10 | yes | yes | yes | SME2.1, FP16 and BF16 matrix results | not found | `apple-m5` | `apple_m5` |
| M6 | Apple11 | yes | yes | yes | as M5, plus FP8 and table lookup (`LUT`, `SME_LUTv2`) | not found | `apple-m6` | **missing** |

Sources:

- **GPU family:** Apple's [Metal Feature Set Tables](https://developer.apple.com/metal/Metal-Feature-Set-Tables.pdf), 23 October 2026 edition, page 2. M3 and M4 are the same family. M5 and M6 are not.
- **Arm features:** Apple publishes no table per chip. These come from [LLVM's processor definitions](https://github.com/llvm/llvm-project/blob/9865d3723cf7e042447f73bd7b4d8cfdbfaee1cf/llvm/lib/Target/AArch64/AArch64Processors.td) at a fixed commit.
- **Zig:** the [0.17.1 target list](https://codeberg.org/ziglang/zig/src/tag/0.17.1/lib/std/Target/aarch64.zig) stops at `apple_m5`. Its [CPU detection](https://codeberg.org/ziglang/zig/src/tag/0.17.1/lib/std/zig/system/darwin/macos.zig) has no M6 entry either.
- **AMX:** Apple has never documented it. The [reverse-engineering notes](https://github.com/corsix/amx) cover M1, M2, M3 and M4 Max. It still ran on M4 next to SME in [university measurements](https://scalable.uni-jena.de/opt/sme/micro.html). Apple exposes it only through Accelerate.

**Compiler targets are not the truth about a chip.** LLVM lists `SPECRES2` for `apple-m5`, but `sysctl hw.optional.arm.FEAT_SPECRES2` reads 0 on an M5 Pro. Detect these at run time instead:

| Feature | `sysctl` name | M5 Pro reading |
|---|---|---|
| Half-precision floats | `hw.optional.arm.FEAT_FP16` | 1 |
| BF16 | `hw.optional.arm.FEAT_BF16` | 1 |
| 8-bit integer matrix multiply | `hw.optional.arm.FEAT_I8MM` | 1 |
| SME, SME2, SME2.1 | `hw.optional.arm.FEAT_SME`, `FEAT_SME2`, `FEAT_SME2p1` | 1, 1, 1 |
| FP16 matrix results | `hw.optional.arm.FEAT_SME_F16F16` | 1 |
| FP8, table lookup (LLVM says M6) | `hw.optional.arm.FEAT_FP8`, `FEAT_LUT`, `FEAT_SME_LUTv2` | 0, 0, 0 |
| SME vector length in bytes | `hw.optional.arm.sme_max_svl_b` | 64 |

## 3. Neural Engine and media engines

| Tier | Neural Engine cores | Video decode | Video encode | ProRes encode and decode |
|---|---|---|---|---|
| M1 | 16 | not published [5] | not published [5] | none listed |
| A18 Pro | 16 | 1 | 1 | 1 |
| M2, M3, M4, M5 | 16 | 1 | 1 | 1 |
| M6 | "Dual 16-core" | 1 | 1 | 1 |
| Every Pro | 16 | 1 | 1 | 1 |
| Every Max | 16 | 1 | 2 | 2 |
| Every Ultra | 32 | 2 | 4 | 4 |

AV1 decode is listed from M3 onwards and on A18 Pro. Sources are the spec pages in table 1.

[5] Apple's M1 spec pages have no media engine entry. The [M1 press release](https://www.apple.com/newsroom/2020/11/apple-unleashes-m1/) only says "media encode and decode engines". Wikipedia lists one decode and one encode engine for H.264 and HEVC.

**JPEG engines: not published for any chip.** The driver reports a count, and `ioreg -c AppleJPEGDriver -r` shows `AppleJPEGNumCores` = 2 on one M5 Pro. Counts for other chips: not found. Do not assume they follow the video engine counts. The same entry shows `AppleJPEGSupports12BitsFormat` = 1, which describes the driver and does not promise a public API for it.

## 4. Caches

Apple publishes neither the system cache nor the CPU cache sizes in its specs. The L2 cache can be read at run time from `hw.perflevelN.l2cachesize` and `hw.perflevelN.cpusperl2`. On an M5 Pro with 15 CPU cores that gives 16 MB for the 5 super cores and 8 MB for each group of 5 performance cores.

System cache sizes below are from [Wikipedia's table](https://en.wikipedia.org/wiki/Apple_silicon). Treat them as unconfirmed.

| Generation | Base | Pro | Max | Ultra |
|---|---|---|---|---|
| M1 | 8 MB | 24 MB | 48 MB | 96 MB |
| M2 | 8 MB | 24 MB | 48 MB | 96 MB |
| M3 | 8 MB | 12 MB | 48 MB [6] | 96 MB |
| M4 | 8 MB | not found | not found | no such chip |
| M5 | 8 MB | 24 MB | 48 MB | 96 MB |
| M6 | not found | no such chip | no such chip | no such chip |

TechInsights [estimates 8 MB](https://www.techinsights.com/node/57635) for M1 to M4 from die photographs, which agrees with the base column.

[6] Disputed. A [MacRumors forum member](https://forums.macrumors.com/threads/m3-pro-max-l2-and-slc-sizes.2410275) measured 64 MB on an M3 Max. This was read from a search extract, not the full thread.

## 5. macOS support

- [macOS 27](https://support.apple.com/en-us/127255) runs on every Mac in table 1, back to the 2020 M1 models.
- No Mac with Apple silicon has been dropped yet, so raising the app's minimum version would not exclude any chip. It would exclude people who have not updated.
- Macs cannot run a macOS older than the one they shipped with, so M4 and later Macs, and the M3 Ultra, never run macOS 14. Only the other M1, M2 and M3 Macs can still be on it (inference from release dates: M4 Macs arrived in October 2024 and M3 Ultra in March 2025).

## What matters most for estimates

- **Bandwidth per GPU core is fairly steady** at roughly 8 to 19 GB/s, but the total differs by 20 times between a MacBook Neo (60 GB/s) and an M5 Ultra (1.2 TB/s).
- **M3 Pro is the odd one out.** It has 150 GB/s, less than M1 Pro and M2 Pro at 200 GB/s.
- **Two chips with the same name can differ in bandwidth.** M3 Max, M4 Max, M5 Max and M6 all do. Only a run-time measurement or conservative tuning copes with that.
- **The smallest targets** are the 8 GB Macs: some M1, M2 and M3 models, and every MacBook Neo. The Neo has the lowest bandwidth and the fewest GPU cores, but newer GPU and Arm features than an M1.
