/**
 * Pre-trade risk checks performed by the engine before accepting an order.
 *
 * These checks are the engine's responsibility — the on-chain contract also
 * enforces margin requirements at settlement time, but rejecting bad orders
 * early prevents wasted gas and orderbook pollution.
 */

import { Order, Position, RiskCheck } from "./types";

const WAD = 10n ** 18n;
const INITIAL_MARGIN_BPS = 1000n; // 10% = 10x leverage max
const MAX_ORDER_SIZE_USD = 1_000_000n * WAD; // $1M per order

export class RiskManager {
  /** Track free collateral per trader (synced from on-chain events) */
  private freeCollateral: Map<string, bigint> = new Map();
  /** Track open positions per trader per market */
  private positions: Map<string, Map<string, Position>> = new Map();

  /**
   * Check whether an order is acceptable before adding it to the book.
   */
  checkOrder(order: Order): RiskCheck {
    // 1. Order size sanity
    const notional = (order.price * order.quantity) / WAD;
    if (notional > MAX_ORDER_SIZE_USD) {
      return {
        allowed: false,
        reason: `Order notional $${notional / WAD} exceeds max $${MAX_ORDER_SIZE_USD / WAD}`,
      };
    }

    // 2. Expiry
    if (order.expiry > 0 && order.expiry < Math.floor(Date.now() / 1000)) {
      return { allowed: false, reason: "Order has expired" };
    }

    // 3. Margin availability
    const requiredMargin = (notional * INITIAL_MARGIN_BPS) / 10_000n;
    const free = this.freeCollateral.get(order.trader) ?? 0n;

    if (free < requiredMargin) {
      return {
        allowed: false,
        reason: `Insufficient free collateral: have ${free}, need ${requiredMargin}`,
        requiredMargin,
      };
    }

    // 4. Position limits — prevent one trader from dominating a side
    // (configurable per market in production; simplified here)
    const pos = this.getPosition(order.trader, order.marketId);
    if (pos && pos.side !== order.side && pos.size > 0n) {
      // Allow reduce-only when crossing sides
      if (order.quantity > pos.size) {
        return {
          allowed: false,
          reason: "Cannot flip position in a single order; reduce first",
        };
      }
    }

    return { allowed: true, requiredMargin };
  }

  updateFreeCollateral(trader: string, amount: bigint): void {
    this.freeCollateral.set(trader, amount);
  }

  updatePosition(position: Position): void {
    if (!this.positions.has(position.trader)) {
      this.positions.set(position.trader, new Map());
    }
    this.positions.get(position.trader)!.set(position.marketId, position);
  }

  private getPosition(trader: string, marketId: string): Position | undefined {
    return this.positions.get(trader)?.get(marketId);
  }
}
