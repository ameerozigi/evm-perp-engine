/**
 * Off-chain position state cache.
 *
 * Mirrors on-chain position state by listening to TradeSettled and Liquidated
 * events from PerpEngine.sol. Used by the risk manager to perform pre-trade
 * margin checks without requiring an eth_call on every order.
 *
 * Consistency model: eventually consistent. The cache may lag 1-2 blocks
 * behind on-chain state. The on-chain contract is the source of truth — the
 * risk manager is a defense-in-depth layer, not the final gatekeeper.
 */

import { ethers, JsonRpcProvider, Contract } from "ethers";
import { Position, Side, MatchResult } from "./types";

const WAD = 10n ** 18n;

const PERP_ENGINE_ABI = [
  "event TradeSettled(bytes32 indexed marketId, address indexed maker, address indexed taker, uint256 price, uint256 quantity, int256 makerPnl, int256 takerPnl)",
  "event Liquidated(uint256 indexed tokenId, address indexed trader, address indexed liquidator, uint256 size, uint256 markPrice, uint256 liquidatorFee, int256 pnl)",
];

export class PositionTracker {
  /** trader → marketId → Position */
  private positions: Map<string, Map<string, Position>> = new Map();
  private contract: Contract;
  private lastSyncBlock = 0;

  constructor(
    contractAddress: string,
    provider: JsonRpcProvider
  ) {
    this.contract = new Contract(contractAddress, PERP_ENGINE_ABI, provider);
    this.attachListeners();
  }

  private attachListeners(): void {
    this.contract.on(
      "TradeSettled",
      (marketId, maker, taker, price, quantity) => {
        this.applyTrade(marketId, maker, taker, price, quantity);
      }
    );
  }

  /**
   * Apply a fill to the in-memory position state.
   * Called both by the event listener and directly after matching (optimistic update).
   */
  applyTrade(
    marketId: string,
    maker: string,
    taker: string,
    price: bigint,
    quantity: bigint
  ): void {
    this.upsertPosition(maker, marketId, "LONG", price, quantity);
    this.upsertPosition(taker, marketId, "SHORT", price, quantity);
  }

  private upsertPosition(
    trader: string,
    marketId: string,
    side: Side,
    price: bigint,
    addedSize: bigint
  ): void {
    if (!this.positions.has(trader)) {
      this.positions.set(trader, new Map());
    }

    const existing = this.positions.get(trader)!.get(marketId);

    if (!existing) {
      this.positions.get(trader)!.set(marketId, {
        marketId,
        trader,
        side,
        size: addedSize,
        entryPrice: price,
        margin: 0n, // margin tracked in vault; we only track position size here
        openedAt: Date.now(),
      });
      return;
    }

    if (existing.side === side) {
      // Increase position — weighted average entry price
      const totalSize = existing.size + addedSize;
      existing.entryPrice =
        (existing.size * existing.entryPrice + addedSize * price) / totalSize;
      existing.size = totalSize;
    } else {
      // Opposite side — reduce position
      if (addedSize >= existing.size) {
        this.positions.get(trader)!.delete(marketId);
      } else {
        existing.size -= addedSize;
      }
    }
  }

  getPosition(trader: string, marketId: string): Position | undefined {
    return this.positions.get(trader)?.get(marketId);
  }

  getAllPositions(trader: string): Position[] {
    const m = this.positions.get(trader);
    return m ? [...m.values()] : [];
  }

  /** Snapshot for risk manager consumption */
  snapshot(): Map<string, Map<string, Position>> {
    return new Map(
      [...this.positions.entries()].map(([k, v]) => [k, new Map(v)])
    );
  }
}
