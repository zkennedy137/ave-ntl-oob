```
# AppleAVE2 NumberOfTemporalLayers: loop-sink OOB write

Kernel OOB write in `com.apple.driver.AppleAVE2` 913.43.1, reachable from an
unentitled app through VideoToolbox. `NumberOfTemporalLayers` feeds a loop that
writes `count + 1` ints into a fixed 20066-slot array, so any value >= 20066
writes one int past the array at `struct + 0x18000`.

Deterministic. No input file, no user interaction, no entitlements.

This is **CVE-2026-112705** (Calif / Chollima; fixed in 26.7.2 and 27.2). Two
sinks exist for the same unclamped value. The publicly documented one faults at
`+0xda78` on `x0 = 0x100000059`; this documents the loop sink at `+0x11c08c`,
its exact array bounds, and the 20066 boundary on this SoC. The public PoCs stop
at the panic; the contribution here is the layout, the boundary, and the fact
that the store completes when the neighbour page is mapped.

## Environment

- iPhone17,5 (iPhone 16e, A18), iOS 27.0.1 (24A446)
- `AppleAVE2` 913.43.1 - `__TEXT_EXEC` vmaddr `0xfffffff0086c2270`, fileoff `0xf4000`
- Encode runs in `videocodecd`; the panic reports that pid

A18 predates MIE/EMTE, which starts at A19. A chain for this device does not
have to defeat pointer tag checks.

## Sink - `AppleAVE2 + 0x11c08c`

```asm
11c030: ldr  x8, [x23, #0x8]        ; params struct
11c074: mov  w10, #0x4678
11c078: add  x10, x8, x10           ; array base
11c07c: ldr  w11, [x8, #0x3760]     ; count, from NTL
11c080: mov  x12, #-1
11c084: str  w24, [x10, x9, lsl #2] ; <-- faulting store
11c088: add  x9, x9, #1
11c08c: add  x12, x12, #1
11c090: cmp  x12, x11
11c094: b.lo 11c084
```

Store precedes the compare, so the loop runs `count + 1` times. `w24` is clamped
(`csel w24, w25, w8, lt`, `w8 = max(w0,1)-1`), so the written value is a small
integer, not controllable.

## Layout

- Struct `0x18000`, `x8 = [session_obj + 0x8]`
- Array `+0x4678`, 20066 ints, ends at exactly `+0x18000`
- Count field `+0x3760`
- `count <= 20065` fits; `count >= 20066` faults on index 20066

All observed bases are `0x20000`-aligned, so `+0x18000` lands in a 32 KB hole
and the next allocation is 32 KB away. The array ends on a page boundary, which
is why the overrun target is a 32 KB block and not a 4 KB one.

## Panic

```
panic(cpu 1 caller 0xfffffff03f3a2f4c): Kernel data abort.
esr: 0x0000000096000047 (Data Abort Exception 0x24; WnR set, DFSC 0x07 = L3 translation)
far: 0xffffffe975b78000
x8:  0xffffffe975b60000  x10: 0xffffffe975b64678
x9:  0x0000000000004e62    x11: 0x0000000000004e62
pc:  0xfffffff03f5a62fc    lr: 0xfffffff03f5a62fc
Panicked task: pid 246 videocodecd
kext: com.apple.driver.AppleAVE2(913.43.1)
```

`pc` is slid; it resolves to `+0x11c08c`. `far` and `x8` are heap addresses from
one boot, present so the fault is legible as a write past the array. Identical
signature across five captures.

## Second sink - teardown, `+0xda78` (`AVE_DLList.c`)

```asm
da60: bl   <getter>
da68: cbz  x0, ...
da78: stp  x0, x0, [x0]     ; <-- fault
da7c: str  x0, [x0, #0x10]
da80: str  wzr, [x0, #0x18]
```

Uninitialised list head, constant `x0 = 0x100000059`, `far 0x100000059`, four
stores at a **fixed** address. Same unclamped value, different array, earlier
boundary: the public reproduction on `iPhone18,1` reaches this sink on the first
encode at `NTL = 16463`. On this SoC the `+0x11c08c` loop faults first at 20066,
so `+0xda78` only surfaces on teardown when the loop store completes. Sessions
left live keep it armed.

## Grooming and partial mitigation

2048 x 64x64 BGRA IOSurfaces (16384 B, one page each), pre-filled `0xAA`,
created after the session and before the encode, single session: the store
**completes**, the encode returns, no panic. Scanning the surfaces gives
`hits=0` - the neighbour is not pixel data, likely an encoder-side allocation.

`+0x18000` is the *base* of the next 32 KB block, so the write lands on an
object header, not on pixel data. 64x64 BGRA is half the block; 128x64 BGRA
(32768 B) is one block, which is the size the harness uses.

## Status

Have: completed kernel-mode write, one dword, fixed offset, deterministic
trigger, exact layout, the exact boundary, the second sink, and a confirmed
completion path when the neighbour is mapped.

Missing: a read, a way to read the written value back, control of the value,
any way to choose what occupies `+0x18000`.

## Fix

On 27.2 the property is rejected in userland with `-12900`
(`kVTPropertyNotSupportedErr`) before any XPC to the encoder, so the trigger
does not reach the kernel at all. The 27.2 encoder also gains 19 runtime checks
covering VPS/SPS/PPS counts, the auxiliary layer arrays and the temporal-layer
range. Advisories: `support.apple.com/en-us/149227`, `/149230`,
`/149521`-`/149524`.

## Dead routes

- `IOSurfaceLookup` post-free -> `0x0`
- `IOConnectMapMemory64` -> `0xe00002c2` on every type
- C.2/C.3 selector scans -> no pointers
- OSData fake struct -> cannot enter a type-isolated zone
- notify UAF -> 600 attempts, `reg_ok=5350`, zero async results

## Open questions

**Runtime.** `IOSurfaceRoot: 0x980b` plus `STALE-READ HIT at groom #0` is the
missing half - read through a reclaimed orphan rather than a lookup. With any
read, `+0x18000` gets identified and the write becomes targetable. A hit oracle
is the cheaper first step: a large Mach message landing at `+0x18000` gives its
`msgh_bits` back to the receiver, which both identifies the allocation and
reads the written dword.

**Static.** Is `IOSurfaceRoot+0x108` (8-byte entries, disc `0xf69b`) the table
that was reached?

## Harness

`poc/main.m` is parameterised. Flags come from `ave.cfg` in the bundle, one
token per line; `argv` is also honoured.

```
--ntl N                 raw NumberOfTemporalLayers
--mode poke|fill|far    NTL = 20066 | 20066+0x8000 | 20066+0x20000
--groom N               N target IOSurfaces, allocated after create
--size WxH              target geometry, default 128x64 (32768 B)
--oracle none|msg|udp   hit oracle
--trigger encode|prepare
--rounds R
--keep                  leave sessions live, arms +0xda78
```

The count is a length dial, not just a one-dword poke: `--mode fill` writes a
constant across the whole neighbour block. The oracle is the point of the
harness - without it every run is a panic with no signal.

## Repro notes

- Log with `fflush` **and** `fsync`; bare `fflush` loses the log to the page
  cache when the kernel panics.
- `count = 20065` is the clean control: 20066 writes, no overrun, no panic.
- Sessions left live keep the teardown sink armed.
- Sign with a Development profile for `get-task-allow` and live `NSLog`;
  `build.sh` signs Distribution and only leaves the file log.

## Files

- `poc/main.m` - parameterised harness
- `poc/ave.cfg` - run configuration
- `poc/Makefile`, `poc/Info.plist` - theos app, arm64, iOS 16.0 target
- `panic-sample.txt` - captured panic

## Credits

Original discovery: Calif / Chollima. `+0x18000` and the 20066 boundary are
independently public in `SKVLENT/iOS27-Research-Exploits`; the `+0xda78`
fingerprint is public in `MchinaMd57764/AVETemporalPoC-CVE-2026-112705`. No
discovery claim is made here.
```

Three follow-ups so the file doesn't describe something that isn't there:

- `poc/main.m` in the repo is still the old minimal trigger (2435 bytes). Commit the harness or the `Harness` and `Files` sections are wrong.
- `poc/ave.cfg` doesn't exist. Commit it with the E1 control content, or drop the line.
- Repo description → `AppleAVE2 NumberOfTemporalLayers loop-sink OOB write, CVE-2026-112705, iOS 27.0.1 (iPhone 16e, A18)`.
