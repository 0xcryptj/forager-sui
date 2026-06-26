# forager-sui

A small, audited-friendly Sui Move package that lets a wallet-cleanup app reclaim storage rebates and burn dust coins **non-custodially**, while collecting a transparent service fee that is **enforced on-chain**.

This is the on-chain layer for [Forager](https://forager.app) — a non-custodial multichain wallet-cleanup dApp. The off-chain TypeScript client builds a [Programmable Transaction Block (PTB)](https://docs.sui.io/concepts/transactions/prog-txn-blocks) that calls into the functions below; the user signs in their wallet.

- **Package:** `forager_sui::rebate_router`
- **License:** MIT
- **Status:** Live on Sui Testnet — see [Deployments](#deployments).

## Why this exists

On Sui, every owned object pays a storage cost up-front and refunds (almost) all of it on deletion. Most wallets end up with hundreds of zero-balance coin objects and dust positions from airdrops, swap leftovers, and dead memecoins — each one quietly locking storage rebate that the user could reclaim.

The off-chain client can already construct a PTB that calls `0x2::coin::destroy_zero` and the like directly. But for a *service* to take a fee on that recovery, it needs:

1. **A fee path that can't be silently rerouted** — not a config-file address that the operator can flip mid-flight.
2. **A fee cap that the chain enforces** — so a buggy or hostile frontend can never charge more than the configured bps against the user's declared rebate.
3. **An attribution event** — so revenue can be audited on-chain without trusting backend logs.

`rebate_router` is the minimum on-chain logic to satisfy those three properties. Everything else (scanning, classifying objects, computing rebate estimates) stays in the client where it belongs.

## What it does — and what it deliberately does not

### Does

- `close_zero_coin<T>` — wraps `coin::destroy_zero` and emits a `CoinClosed` event.
- `burn_coin_full<T>` / `burn_coin_portion<T>` — sends a coin (or a split of one) to `@0xdead`, emits `CoinBurned`. Useful for retiring memecoin balances the user wants permanently destroyed.
- `collect_fee(&Config, fee, declared_gross_rebate)` — forwards `fee` (a `Coin<SUI>`) to the on-chain-governed fee recipient, but **only** if `fee_amount * 10_000 ≤ declared_gross_rebate * fee_bps`. Emits `FeeCollected` with both numbers.
- Admin-only `set_fee_recipient` and `set_fee_bps` (capped at 10% by `MAX_FEE_BPS`).
- View functions for `fee_recipient`, `fee_bps`, `version`.

### Does not (intentionally)

- **No generic NFT deletion.** `0x2::object::delete` requires the *defining module* to extract the object's `UID` — a router cannot generically destroy arbitrary owned objects. A future module can ship per-collection adapters or a Kiosk-mediated path for known-friendly collections, but a one-size-fits-all `delete_object` would compile and revert at runtime, so it isn't here.
- **No fee custody.** Fees flow directly from the user's wallet to the recipient in the same transaction; nothing accrues inside the module.
- **No price oracles, no slippage logic, no token whitelists.** This is plumbing, not policy.

## Security model

| Risk | Mitigation |
|---|---|
| Operator silently changes fee recipient | Recipient lives in a shared `Config` object, gated by an `AdminCap`. Rotation emits a `FeeRecipientUpdated` event. |
| Frontend overcharges fee | `collect_fee` aborts when `fee > declared_gross_rebate * fee_bps / 10_000`. The user signs `declared_gross_rebate` as a PTB input, so they're attesting to the number. |
| Admin sets a usurious fee | `MAX_FEE_BPS = 1000` (10%). Hardcoded; only an upgrade can change it. |
| Custody / rug | The package never holds user funds. All movement is intra-PTB; the user signs every transfer. |
| Lost AdminCap | Use the `UpgradeCap` to publish a new version; the lost cap remains valid but inert if the recipient is set correctly. (Keep the AdminCap on a hardware wallet.) |
| Version mismatch with future upgrades | `collect_fee` asserts `config.version == VERSION` so old packages cannot accept fees against a new config. |

## Usage

### Prerequisites

- [Sui CLI](https://docs.sui.io/guides/developer/getting-started/sui-install) (tested against 1.74.x).
- An address with some SUI for gas (`sui client faucet` for testnet).

### Build & test

```bash
sui move build
sui move test
```

All ten tests should pass and the build should be warning-free.

### Publish

```bash
sui client publish --gas-budget 200000000
```

The publish transaction creates three things:

| Object | Owner | Purpose |
|---|---|---|
| `rebate_router::Config` | **Shared** | Holds `fee_recipient` and `fee_bps`. Passed to `collect_fee`. |
| `rebate_router::AdminCap` | Publisher | Gates `set_fee_recipient` and `set_fee_bps`. **Keep on a hardware wallet.** |
| `0x2::package::UpgradeCap` | Publisher | Standard Sui upgrade authority. |

Save the package ID, the `Config` object ID, and both caps' object IDs from the publish output — your client needs the package ID and Config ID; you only need the caps when you actually want to use them.

### Calling from a PTB (TypeScript example)

```ts
import { Transaction } from "@mysten/sui/transactions";
import { SuiClient } from "@mysten/sui/client";

const PACKAGE_ID = "0x...";    // from publish output
const CONFIG_ID = "0x...";     // shared Config object id

const tx = new Transaction();
tx.setSender(userAddress);

// 1. Close N zero-balance coin objects
for (const { objectId, coinType } of zeroCoins) {
  tx.moveCall({
    target: `${PACKAGE_ID}::rebate_router::close_zero_coin`,
    typeArguments: [coinType],
    arguments: [tx.object(objectId)],
  });
}

// 2. Burn dust portions
for (const { objectId, coinType, amount } of dustToBurn) {
  tx.moveCall({
    target: `${PACKAGE_ID}::rebate_router::burn_coin_portion`,
    typeArguments: [coinType],
    arguments: [tx.object(objectId), tx.pure.u64(amount)],
  });
}

// 3. Collect fee from gas coin
const [feeCoin] = tx.splitCoins(tx.gas, [tx.pure.u64(feeAmount)]);
tx.moveCall({
  target: `${PACKAGE_ID}::rebate_router::collect_fee`,
  arguments: [
    tx.object(CONFIG_ID),
    feeCoin,
    tx.pure.u64(estimatedGrossRebate),
  ],
});

// User signs in their wallet
```

### Rotating the fee recipient (admin)

```bash
sui client call \
  --package <PACKAGE_ID> \
  --module rebate_router \
  --function set_fee_recipient \
  --args <ADMIN_CAP_ID> <CONFIG_ID> <NEW_RECIPIENT_ADDRESS> \
  --gas-budget 10000000
```

## Deployments

| Network | Status | Package ID | Config ID | Notes |
|---|---|---|---|---|
| **Testnet** | Live | `0x7347017a94c423cbdffe17e54aacfc06c8ff1da9ac8aae615e8ba8184a546e42` | `0x07272173e59261e0863b1833aff49e712ad9bb92b2878d2b99868163917c45e8` | [`9vj4YBMrZ5cgEbpS3eYa6ygUmb9Z9gnQC3PFmvRov7uY`](https://suiscan.xyz/testnet/tx/9vj4YBMrZ5cgEbpS3eYa6ygUmb9Z9gnQC3PFmvRov7uY) |
| **Mainnet** | Not yet deployed | — | — | Pending |

## Repository layout

```
.
├── Move.toml
├── sources/
│   └── rebate_router.move      # All on-chain logic
├── tests/
│   └── rebate_router_tests.move # 10 unit tests
├── docs/
│   └── ARCHITECTURE.md          # PTB flow + safety reasoning
└── .github/workflows/ci.yml     # `sui move build` + `sui move test` on push
```

## Contributing

Open an issue or PR. Anything that:

- Increases the surface area of the on-chain trust assumptions (e.g., custody, oracles, whitelists), or
- Adds generic destroy logic that doesn't actually work on-chain,

will be politely declined. Adapters for specific NFT collections that ship their own `burn`/`destroy` entry functions are welcome.

## License

[MIT](./LICENSE).
