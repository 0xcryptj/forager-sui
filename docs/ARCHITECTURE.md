# Architecture

`forager_sui::rebate_router` is intentionally small. This doc explains the design choices and the PTB flow that off-chain clients are expected to build.

## On-chain objects

```
                          ┌─────────────────────────┐
                          │      Config (shared)    │
                          │ ─────────────────────── │
                          │  version: u64 (= 1)     │
                          │  fee_recipient: address │
                          │  fee_bps: u16  (≤ 1000) │
                          └────────────┬────────────┘
                                       │
              ┌────────────────────────┼────────────────────────┐
              │                        │                        │
   ┌──────────▼──────────┐  ┌──────────▼──────────┐  ┌──────────▼──────────┐
   │     AdminCap        │  │   any user wallet   │  │     UpgradeCap       │
   │ (owned by admin —   │  │ (calls collect_fee) │  │ (owned by publisher) │
   │  rotate recipient,  │  │                     │  │   — standard Sui     │
   │  set bps)           │  │                     │  │   package upgrades   │
   └─────────────────────┘  └─────────────────────┘  └─────────────────────┘
```

The shared `Config` lets *any* user transaction reference it as input; the `AdminCap` is what gates *mutation*.

## The PTB flow

A typical recovery transaction contains three logical phases, all in one PTB so they're atomic:

```
┌─────────────────────────────────────────────────────────────────────┐
│                        Single Programmable Tx                       │
│                                                                     │
│  Phase 1 — Close zero-balance coins (any number)                    │
│  ─────────────────────────────────────────────                      │
│    for each zero-balance Coin<T>:                                   │
│      rebate_router::close_zero_coin<T>(coin)                        │
│                                                                     │
│  Phase 2 — Burn dust portions (any number)                          │
│  ──────────────────────────────────────────                         │
│    for each dust Coin<T>:                                           │
│      rebate_router::burn_coin_portion<T>(&mut coin, amount)         │
│         (sends `amount` to @0xdead)                                 │
│                                                                     │
│  Phase 3 — Collect fee                                              │
│  ──────────────────────                                             │
│    [fee_coin] = SplitCoins(tx.gas, [fee_amount])                    │
│    rebate_router::collect_fee(&Config, fee_coin,                    │
│                               declared_gross_rebate)                │
│                                                                     │
└─────────────────────────────────────────────────────────────────────┘
```

Atomicity matters: if `collect_fee` aborts (e.g. the frontend miscomputed and tried to overcharge), the entire PTB reverts — no coins were closed, no rebate was claimed, no fee was paid. The user's state is unchanged.

## Why `declared_gross_rebate` is a PTB input, not a contract-computed value

The intuitive request is "the contract should compute the rebate itself, then take its slice." We can't:

- Storage rebate from a `destroy_zero` call accrues to the **transaction's rebate address** (default: the sender), not to a value the next Move call can see.
- There is no Move API to introspect "how much rebate has this PTB earned so far?"

So the rebate amount has to be computed off-chain (by walking the user's owned objects and summing each one's `storageRebate`) and passed in as a PTB input. The user signs the PTB, including that input, before the wallet broadcasts it — so they're cryptographically attesting that **this is the rebate they expect**. The contract's job is then narrow: ensure the fee being collected doesn't exceed `declared_gross_rebate * fee_bps / 10_000`.

If the frontend lies (passes a `declared_gross_rebate` higher than reality), the user is overcharged relative to *actual* rebate — but never more than `fee_bps` against the number they signed for. The wallet UI is where that number gets displayed; the contract is the rate limiter.

## Why no generic NFT delete

Sui's `0x2::object::delete` takes a `UID`. You cannot construct a `UID` from outside the module that defined it — that's the whole point of Sui's object capability model. A generic "delete this NFT" entry function would either:

1. Take a `UID` directly, which a router cannot construct (compile error), or
2. Try to delete an object and revert at runtime because no public destructor exists.

The only correct paths are:

- **Per-collection adapters.** Wrap the destroy entry function that the collection's authors published (if any).
- **Kiosk-mediated flow.** For NFTs in `Kiosk`s where the policy allows withdrawal + the collection ships a `burn` entry, the router can compose them. Niche, but real.
- **Coordinator pattern.** A privileged "collection trustee" module that the collection opts into. Adoption risk; not worth shipping until there's demand.

v1 ships the generic-and-correct subset (coins). v2 can add per-collection adapters as customer demand justifies the audit scope.

## Why `coin::destroy_zero` is wrapped, not called directly

The off-chain client could call `0x2::coin::destroy_zero` straight from the PTB and skip this module for closes. Wrapping it costs an extra `moveCall` per coin but earns:

- **Attribution.** Every close emits a `CoinClosed` event from this package, making revenue and usage easy to aggregate via `queryEvents`.
- **Future hooks.** If we later want per-coin telemetry, throttling, or paid-tier features, the function exists to extend.

The cost is a few thousand gas units per call. On a wallet with hundreds of objects this matters, so the off-chain client may choose to call `coin::destroy_zero` directly for the bulk of closes and route only a sentinel close + the fee through this package. That's a client policy decision; the on-chain contract is happy either way.

## Upgrade story

The package is published with an `UpgradeCap` owned by the publisher. To roll out a new version:

1. Modify the source, bump `VERSION` to 2.
2. `sui client upgrade --upgrade-capability <UPGRADE_CAP_ID>`.
3. Existing `Config` objects still have `version = 1` and will be rejected by the new `collect_fee`. Migrate via an admin-only function that bumps the field, or accept both versions during a deprecation window.

The hardcoded `MAX_FEE_BPS = 1000` and the burn-sink address `@0xdead` are both compile-time constants. Changing them requires an upgrade, not just a `Config` mutation — a deliberate choice so the worst-case fee envelope cannot be widened by losing or rotating the AdminCap.
