# evm-perp-engine

![CI](https://github.com/ameerozigi/evm-perp-engine/actions/workflows/ci.yml/badge.svg)
![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)
![Solidity](https://img.shields.io/badge/Solidity-0.8.24-363636)
![Foundry](https://img.shields.io/badge/Built%20with-Foundry-FFDB1C)

Off-chain perpetuals matching engine with on-chain Solidity settlement. Reference implementation of the GlacierX Protocol core architecture — a CLOB-based perpetuals exchange with ERC-1155 position tokens, isolated margin, and permissionless liquidation.

---

## Architecture

```
┌──────────────────────────────────────────────────────────┐
│                     OFF-CHAIN ENGINE                     │
│                                                          │
│  Trader  ──► RPC endpoint                               │
│               │                                          │
│               ▼                                          │
│         Risk Manager                                     │
│         (margin check, position limits)                  │
│               │ accept                                   │
│               ▼                                          │
│         Orderbook (CLOB)                                 │
│         bids: sorted descending                          │
│         asks: sorted ascending                           │
│               │                                          │
│         Matcher (price-time priority)                    │
│               │ MatchResult[]                            │
│               ▼                                          │
│         Settler                                          │
│         (ECDSA sign + batch every 2s or 20 fills)        │
└──────────────────┬───────────────────────────────────────┘
                   │ batchSettle(results, sigs)
┌──────────────────▼───────────────────────────────────────┐
│                    ON-CHAIN CONTRACTS                     │
│                                                          │
│  PerpEngine.sol                                          │
│    verify engine ECDSA signature                         │
│    check maker + taker margin                            │
│    ──► PositionManager.openPosition()   (ERC-1155 mint)  │
│    ──► CollateralVault.lockMargin()                      │
│                                                          │
│  LiquidationEngine.sol (permissionless)                  │
│    read mark price from oracle                           │
│    check health factor < 1.0                             │
│    close position, pay liquidator fee                    │
└──────────────────────────────────────────────────────────┘
```

---

## Trust Model

**Why is off-chain matching safe?**

The engine key authorizes settlement — but it cannot:
- Create collateral that isn't on-chain
- Settle at a price that wasn't in the signed MatchResult
- Move funds outside the vault/position accounting system

The worst-case engine compromise is incorrect trade prices. Mitigations:
- Oracle-bounded price deviation check on settlement (TODO: v2)
- Engine key rotation via `addEngine` / `removeEngine` without system downtime
- Slippage limits enforced in the Risk Manager before fills reach the engine

**Position tokens (ERC-1155)**

Long and short positions are separate token IDs — you cannot accidentally net a position by transferring tokens. `tokenId = keccak256(marketId, trader, side, entryPrice)`. Transferring a position token transfers economic exposure; the vault margin stays with the original account until explicit close.

---

## Contracts

| Contract | Role |
|---|---|
| `PerpEngine.sol` | Core settlement. Verifies engine ECDSA sig, checks margin, updates positions. |
| `PositionManager.sol` | ERC-1155 position registry. Mint on open, burn on close. |
| `CollateralVault.sol` | Isolated margin vault. Only PerpEngine can lock/release margin. |
| `LiquidationEngine.sol` | Permissionless liquidation. Anyone earns the fee for liquidating underwater positions. |
| `PositionMath.sol` | Pure library: PnL, health factor, liquidation price, maintenance margin. |
| `OrderTypes.sol` | Shared struct definitions — single source of truth for on-chain and off-chain. |

---

## Local Development

**Prerequisites**: Foundry, Node.js 20+

```bash
# Contracts
forge build --root contracts
forge test --root contracts -vvv
forge coverage --root contracts

# Engine
cd engine
npm install
npm run build
npm test
```

**Deploy to local Anvil:**
```bash
anvil &
PRIVATE_KEY=0xac0974... \
RPC_URL=http://localhost:8545 \
ENGINE_ADDRESS=0x70997970... \
USDC_ADDRESS=<deploy mock USDC first> \
ORACLE_ADDRESS=<mock oracle> \
npx ts-node scripts/deploy.ts
```

---

## Matching Engine

The engine is a standard **price-time priority CLOB**:
- Bids sorted descending by price, asks ascending
- Within a price level, orders fill in order of `receivedAt` (FIFO)
- Execution price is always the **maker's** price (resting order)
- Takers receive price improvement when crossing a better-priced level

**Settler batching**: fills accumulate for up to 2 seconds or 20 fills, whichever comes first. A single `batchSettle()` call settles all fills atomically. If the batch reverts, fills are re-queued.

---

## License

MIT
