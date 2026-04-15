/**
 * Price-level orderbook implementation.
 *
 * Bids and asks are stored as sorted maps keyed by price (bigint).
 * Within a price level, orders are sorted by receivedAt (price-time priority).
 *
 * Design notes:
 * - We use Maps with bigint keys. JavaScript Maps maintain insertion order,
 *   but we need price-sorted iteration. We re-sort on each insert when the
 *   sorted key array is accessed. For low-volume markets this is fine; for
 *   high-frequency markets a skip list or RB-tree would be preferred.
 * - Prices are stored as bigint (1e18 precision) to match the Solidity types
 *   exactly, avoiding any floating-point rounding in the matching path.
 */

import { Order, PriceLevel, Orderbook, Side } from "./types";

export class OrderbookManager {
  private books: Map<string, Orderbook> = new Map();

  getOrCreate(marketId: string): Orderbook {
    if (!this.books.has(marketId)) {
      this.books.set(marketId, {
        marketId,
        bids: new Map(),
        asks: new Map(),
        lastUpdatedAt: Date.now(),
      });
    }
    return this.books.get(marketId)!;
  }

  /**
   * Add an order to the orderbook.
   * Returns the price level it was added to.
   */
  addOrder(order: Order): void {
    const book = this.getOrCreate(order.marketId);
    const side = order.side === "LONG" ? book.bids : book.asks;

    if (!side.has(order.price)) {
      side.set(order.price, {
        price: order.price,
        orders: [],
        totalQty: 0n,
      });
    }

    const level = side.get(order.price)!;
    level.orders.push(order);
    level.totalQty += order.remainingQty;
    book.lastUpdatedAt = Date.now();
  }

  /**
   * Remove an order from the orderbook (on fill, cancel, or expiry).
   */
  removeOrder(order: Order): void {
    const book = this.books.get(order.marketId);
    if (!book) return;

    const side = order.side === "LONG" ? book.bids : book.asks;
    const level = side.get(order.price);
    if (!level) return;

    const idx = level.orders.findIndex((o) => o.id === order.id);
    if (idx === -1) return;

    level.totalQty -= level.orders[idx].remainingQty;
    level.orders.splice(idx, 1);

    if (level.orders.length === 0) {
      side.delete(order.price);
    }
  }

  /**
   * Reduce remaining quantity of an order within its level.
   */
  reduceOrder(order: Order, filledQty: bigint): void {
    const book = this.books.get(order.marketId);
    if (!book) return;

    const side = order.side === "LONG" ? book.bids : book.asks;
    const level = side.get(order.price);
    if (!level) return;

    const o = level.orders.find((x) => x.id === order.id);
    if (!o) return;

    o.remainingQty -= filledQty;
    level.totalQty -= filledQty;

    if (o.remainingQty === 0n) {
      this.removeOrder(order);
    }
  }

  /**
   * Best bid price (highest). Returns undefined if no bids.
   */
  bestBid(marketId: string): bigint | undefined {
    const book = this.books.get(marketId);
    if (!book || book.bids.size === 0) return undefined;
    return maxKey(book.bids);
  }

  /**
   * Best ask price (lowest). Returns undefined if no asks.
   */
  bestAsk(marketId: string): bigint | undefined {
    const book = this.books.get(marketId);
    if (!book || book.asks.size === 0) return undefined;
    return minKey(book.asks);
  }

  /**
   * Get sorted bid price levels (descending by price).
   */
  getBidLevels(marketId: string): PriceLevel[] {
    const book = this.books.get(marketId);
    if (!book) return [];
    return [...book.bids.values()].sort((a, b) =>
      a.price > b.price ? -1 : a.price < b.price ? 1 : 0
    );
  }

  /**
   * Get sorted ask price levels (ascending by price).
   */
  getAskLevels(marketId: string): PriceLevel[] {
    const book = this.books.get(marketId);
    if (!book) return [];
    return [...book.asks.values()].sort((a, b) =>
      a.price < b.price ? -1 : a.price > b.price ? 1 : 0
    );
  }

  getBook(marketId: string): Orderbook | undefined {
    return this.books.get(marketId);
  }
}

function maxKey(map: Map<bigint, PriceLevel>): bigint {
  let max: bigint | undefined;
  for (const k of map.keys()) {
    if (max === undefined || k > max) max = k;
  }
  return max!;
}

function minKey(map: Map<bigint, PriceLevel>): bigint {
  let min: bigint | undefined;
  for (const k of map.keys()) {
    if (min === undefined || k < min) min = k;
  }
  return min!;
}
