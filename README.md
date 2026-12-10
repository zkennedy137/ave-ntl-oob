# AppleAVE2 NumberOfTemporalLayers heap overflow

Kernel OOB write in `com.apple.driver.AppleAVE2` 913.43.1, reachable from an
unentitled app through VideoToolbox. `NumberOfTemporalLayers` feeds a loop that
writes `count + 1` ints into a fixed 20066-slot array, so any value >= 20066
writes one int past the array at `struct + 0x18000`.

Deterministic. No input file, no user interaction, no entitlements.

Separate from CVE-2026-112705: different field, different sink, different
function. 112705 is `NTL-1` at `[object+0x3760]` with no clamp and never touches
`AFKUserClient`; this is a loop bound in the temporal-layer table init.

## Environment

- iPhone17,5 iPhone 16e (A18), iOS 27.0.1 (24A446)
- `AppleAVE2` 913.43.1 - `__TEXT_EXEC` vmaddr `0xfffffff0086c2270`, fileoff `0xf4000`
- Encode runs in `videocodecd`; the panic reports that pid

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

## Panic

```
Kernel data abort, esr 0x96000047   (WnR set, level-3 translation)
far 0xffffffe975b78000
x8  0xffffffe975b60000   x10 0xffffffe975b64678
x9  0x0000000000004e62   x11 0x0000000000004e62
pc  0xfffffff03f5a62fc   (AppleAVE2 + 0x11c08c)
```

Identical signature across five captures. All bases are `0x20000`-aligned, so
`+0x18000` lands in a 32 KB hole and the next allocation is 32 KB away.

## Partial mitigation

2048 x 64x64 BGRA IOSurfaces (16384 B, one page each), pre-filled `0xAA`,
created after the session and before the encode, single session: the store
**completes**, the encode returns, no panic. Scanning the surfaces gives
`hits=0` - the neighbour is not pixel data, likely an encoder-side allocation.

## Second bug - teardown, `+0xda78` (`AVE_DLList.c`)

```asm
da60: bl   <getter>
da68: cbz  x0, ...
da78: stp  x0, x0, [x0]     ; <-- fault
da7c: str  x0, [x0, #0x10]
da80: str  wzr, [x0, #0x18]
```

Uninitialised list head, constant `x0 = 0x100000059`, `far 0x100000059`, four
stores at a **fixed** address. Fires on app exit or deletion.

## Status

Have: completed kernel-mode write, one dword, fixed offset, deterministic
trigger, exact layout, plus a second bug at a fixed address.

Missing: a read, any way to observe the write, control of the value, any way to
aim the destination.

## Routes already dead here

- `IOSurfaceLookup` post-free -> `0x0`
- `IOConnectMapMemory64` -> `0xe00002c2` on every type
- C.2/C.3 selector scans -> no pointers
- OSData fake struct -> cannot enter a type-isolated zone
- notify UAF -> 600 attempts, `reg_ok=5350`, zero async results

## Ask

`IOSurfaceRoot: 0x980b` plus `STALE-READ HIT at groom #0` is exactly the missing
half - read through a reclaimed orphan rather than a lookup. With any read,
`+0x18000` gets identified and the write becomes targetable.

Also: is `IOSurfaceRoot+0x108` (8-byte entries, disc `0xf69b`) the table that
was reached?

## Repro notes

- Log with `fflush` **and** `fsync`; bare `fflush` loses the log to the page
  cache when the kernel panics.
- `count = 20065` is the clean control: 20066 writes, no overrun, no panic.
- Sessions left live keep the teardown crash armed.

## Files

- `poc/main.m` - minimal trigger
- `poc/Makefile`, `poc/Info.plist` - theos app, arm64, iOS 16.0 target
- `panic-sample.txt` - captured panic
