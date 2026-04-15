/**
 * Price-time priority matching algorithm.
 *
 * Algorithm:
 *   For each incoming aggressive order (taker):
 *     Walk resting orders from best price inward:
 *       For each price level (price-time priority within level):
 *         Match against resting orders until:
 *           - Taker is fully filled, or
 *           - No more matching resting orders at acceptable prices
 *
 * Crossing price: taker's limit price must cross the best resting price.
 *   - BUY taker: taker.price >= best_ask
 *   - SELL taker: taker.price <= best_bid
 *
 * Execution price: the resting (maker) order's price (standard CLOB behavior).
 * This gives the taker price improvement over their limit when the book is
 * better than their limit.
 */

import { Order, Fill, MatchResult } from "./types";
import { OrderbookManager } from "./orderbook";

const WAD = 10n ** 18n;

// Fees in bps
const MAKER_FEE_BPS = 5n;
const TAKER_FEE_BPS = 10n;

export interface MatchOutput {
  fills: Fill[];
  results: MatchResult[];
  remainingQty: bigint;
}

export class Matcher {
  private engineNonce: Map<string, bigint> = new Map();

  constructor(private readonly book: OrderbookManager) {}

  /**
   * Match an incoming order against the resting book.
   *
   * Modifies the orderbook in-place (reduces resting order qty on fills).
   * Returns fills and MatchResult structs ready for on-chain settlement.
   */
  match(incoming: Order): MatchOutput {
    const fills: Fill[] = [];
    const results: MatchResult[] = [];
    let remaining = incoming.remainingQty;

    if (incoming.side === "LONG") {
      // Buy taker — match against asks (ascending price)
      const askLevels = this.book.getAskLevels(incoming.marketId);

      for (const level of askLevels) {
        if (remaining === 0n) break;
        if (incoming.price < level.price) break; // price doesn't cross

        for (const restingOrder of [...level.orders]) {
          if (remaining === 0n) break;

          const fillQty =
            remaining < restingOrder.remainingQty
              ? remaining
              : restingOrder.remainingQty;

          const fill: Fill = {
            makerOrderId: restingOrder.id,
            takerOrderId: incoming.id,
            maker: restingOrder.trader,
            taker: incoming.trader,
            price: level.price, // maker's price
            quantity: fillQty,
            timestamp: Date.now(),
          };

          fills.push(fill);
          results.push(this.buildMatchResult(incoming, restingOrder, fill));

          this.book.reduceOrder(restingOrder, fillQty);
          remaining -= fillQty;
        }
      }
    } else {
      // Sell taker — match against bids (descending price)
      const bidLevels = this.book.getBidLevels(incoming.marketId);

      for (const level of bidLevels) {
        if (remaining === 0n) break;
        if (incoming.price > level.price) break; // price doesn't cross

        for (const restingOrder of [...level.orders]) {
          if (remaining === 0n) break;

          const fillQty =
            remaining < restingOrder.remainingQty
              ? remaining
              : restingOrder.remainingQty;

          const fill: Fill = {
            makerOrderId: restingOrder.id,
            takerOrderId: incoming.id,
            maker: restingOrder.trader,
            taker: incoming.trader,
            price: level.price,
            quantity: fillQty,
            timestamp: Date.now(),
          };

          fills.push(fill);
          results.push(this.buildMatchResult(restingOrder, incoming, fill));

          this.book.reduceOrder(restingOrder, fillQty);
          remaining -= fillQty;
        }
      }
    }

    // Add unfilled remainder to the book (for LIMIT orders)
    if (
      remaining > 0n &&
      incoming.orderType === "LIMIT" &&
      incoming.expiry === 0
    ) {
      const restingOrder = { ...incoming, remainingQty: remaining };
      this.book.addOrder(restingOrder);
    }

    return { fills, results, remainingQty: remaining };
  }

  private buildMatchResult(
    maker: Order,
    taker: Order,
    fill: Fill
  ): MatchResult {
    const nonce = this.nextNonce(maker.marketId);
    const notional = (fill.price * fill.quantity) / WAD;
    const makerFee = (notional * MAKER_FEE_BPS) / 10_000n;
    const takerFee = (notional * TAKER_FEE_BPS) / 10_000n;

    return {
      marketId: maker.marketId,
      maker: maker.trader,
      taker: taker.trader,
      makerSide: maker.side,
      price: fill.price,
      quantity: fill.quantity,
      makerFee,
      takerFee,
      timestamp: fill.timestamp,
      nonce,
    };
  }

  private nextNonce(marketId: string): bigint {
    const n = (this.engineNonce.get(marketId) ?? 0n) + 1n;
    this.engineNonce.set(marketId, n);
    return n;
  }
}
