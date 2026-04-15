import { OrderbookManager } from "../src/orderbook";
import { Order } from "../src/types";

const MARKET = "0x" + "45544855534400000000000000000000000000000000000000000000000000000".slice(0, 64);

function makeOrder(
  id: string,
  trader: string,
  side: "LONG" | "SHORT",
  price: bigint,
  qty: bigint,
  receivedAt = Date.now()
): Order {
  return {
    id,
    marketId: MARKET,
    trader,
    side,
    orderType: "LIMIT",
    price,
    quantity: qty,
    remainingQty: qty,
    nonce: 1n,
    expiry: 0,
    signature: "0x",
    receivedAt,
    status: "OPEN",
  };
}

describe("OrderbookManager", () => {
  let book: OrderbookManager;

  beforeEach(() => {
    book = new OrderbookManager();
  });

  test("adds bid and retrieves best bid", () => {
    book.addOrder(makeOrder("1", "0xA", "LONG", 2000n * 10n ** 18n, 1n * 10n ** 18n));
    book.addOrder(makeOrder("2", "0xB", "LONG", 2001n * 10n ** 18n, 1n * 10n ** 18n));

    expect(book.bestBid(MARKET)).toBe(2001n * 10n ** 18n);
  });

  test("adds ask and retrieves best ask", () => {
    book.addOrder(makeOrder("3", "0xC", "SHORT", 2002n * 10n ** 18n, 1n * 10n ** 18n));
    book.addOrder(makeOrder("4", "0xD", "SHORT", 2005n * 10n ** 18n, 1n * 10n ** 18n));

    expect(book.bestAsk(MARKET)).toBe(2002n * 10n ** 18n);
  });

  test("returns undefined bestBid on empty book", () => {
    expect(book.bestBid(MARKET)).toBeUndefined();
  });

  test("bid levels sorted descending", () => {
    book.addOrder(makeOrder("1", "0xA", "LONG", 1900n * 10n ** 18n, 1n * 10n ** 18n));
    book.addOrder(makeOrder("2", "0xB", "LONG", 2000n * 10n ** 18n, 1n * 10n ** 18n));
    book.addOrder(makeOrder("3", "0xC", "LONG", 1950n * 10n ** 18n, 1n * 10n ** 18n));

    const levels = book.getBidLevels(MARKET);
    expect(levels[0].price).toBe(2000n * 10n ** 18n);
    expect(levels[1].price).toBe(1950n * 10n ** 18n);
    expect(levels[2].price).toBe(1900n * 10n ** 18n);
  });

  test("ask levels sorted ascending", () => {
    book.addOrder(makeOrder("1", "0xA", "SHORT", 2005n * 10n ** 18n, 1n * 10n ** 18n));
    book.addOrder(makeOrder("2", "0xB", "SHORT", 2003n * 10n ** 18n, 1n * 10n ** 18n));
    book.addOrder(makeOrder("3", "0xC", "SHORT", 2010n * 10n ** 18n, 1n * 10n ** 18n));

    const levels = book.getAskLevels(MARKET);
    expect(levels[0].price).toBe(2003n * 10n ** 18n);
    expect(levels[1].price).toBe(2005n * 10n ** 18n);
    expect(levels[2].price).toBe(2010n * 10n ** 18n);
  });

  test("removeOrder removes order and level if empty", () => {
    const order = makeOrder("1", "0xA", "LONG", 2000n * 10n ** 18n, 1n * 10n ** 18n);
    book.addOrder(order);
    book.removeOrder(order);

    expect(book.bestBid(MARKET)).toBeUndefined();
  });

  test("reduceOrder updates remainingQty", () => {
    const order = makeOrder("1", "0xA", "LONG", 2000n * 10n ** 18n, 10n * 10n ** 18n);
    book.addOrder(order);
    book.reduceOrder(order, 3n * 10n ** 18n);

    const levels = book.getBidLevels(MARKET);
    expect(levels[0].totalQty).toBe(7n * 10n ** 18n);
  });

  test("multiple orders at same price preserve insertion order", () => {
    const t0 = 1000;
    const t1 = 1001;
    book.addOrder(makeOrder("first", "0xA", "LONG", 2000n * 10n ** 18n, 1n * 10n ** 18n, t0));
    book.addOrder(makeOrder("second", "0xB", "LONG", 2000n * 10n ** 18n, 2n * 10n ** 18n, t1));

    const level = book.getBidLevels(MARKET)[0];
    expect(level.orders[0].id).toBe("first");
    expect(level.orders[1].id).toBe("second");
  });
});
