import { Matcher } from "../src/matcher";
import { OrderbookManager } from "../src/orderbook";
import { Order } from "../src/types";

const MARKET = "0x" + "45544855534400000000000000000000000000000000000000000000000000000".slice(0, 64);
const WAD = 10n ** 18n;

let _id = 0;
function makeOrder(
  trader: string,
  side: "LONG" | "SHORT",
  price: bigint,
  qty: bigint,
  type: "LIMIT" | "MARKET" | "POST_ONLY" | "IOC" = "LIMIT"
): Order {
  return {
    id: `order_${++_id}`,
    marketId: MARKET,
    trader,
    side,
    orderType: type,
    price,
    quantity: qty,
    remainingQty: qty,
    nonce: BigInt(_id),
    expiry: 0,
    signature: "0x",
    receivedAt: Date.now(),
    status: "OPEN",
  };
}

describe("Matcher", () => {
  let book: OrderbookManager;
  let matcher: Matcher;

  beforeEach(() => {
    _id = 0;
    book = new OrderbookManager();
    matcher = new Matcher(book);
  });

  test("buy order crosses sell — full fill", () => {
    const sellOrder = makeOrder("seller", "SHORT", 2000n * WAD, 1n * WAD);
    book.addOrder(sellOrder);

    const buyOrder = makeOrder("buyer", "LONG", 2000n * WAD, 1n * WAD);
    const { fills, results, remainingQty } = matcher.match(buyOrder);

    expect(fills).toHaveLength(1);
    expect(fills[0].quantity).toBe(1n * WAD);
    expect(fills[0].price).toBe(2000n * WAD);
    expect(fills[0].maker).toBe("seller");
    expect(fills[0].taker).toBe("buyer");
    expect(remainingQty).toBe(0n);

    expect(results).toHaveLength(1);
    expect(results[0].makerSide).toBe("SHORT");
  });

  test("sell order crosses buy — full fill", () => {
    const buyOrder = makeOrder("buyer", "LONG", 2000n * WAD, 1n * WAD);
    book.addOrder(buyOrder);

    const sellOrder = makeOrder("seller", "SHORT", 2000n * WAD, 1n * WAD);
    const { fills, remainingQty } = matcher.match(sellOrder);

    expect(fills).toHaveLength(1);
    expect(remainingQty).toBe(0n);
  });

  test("partial fill — taker larger than resting", () => {
    book.addOrder(makeOrder("seller", "SHORT", 2000n * WAD, 1n * WAD));

    const bigBuy = makeOrder("buyer", "LONG", 2000n * WAD, 3n * WAD);
    const { fills, remainingQty } = matcher.match(bigBuy);

    // Fills 1 ETH, remaining 2 ETH goes to book
    expect(fills[0].quantity).toBe(1n * WAD);
    expect(remainingQty).toBe(2n * WAD);

    // Remaining bid should be in the book now
    expect(book.bestBid(MARKET)).toBe(2000n * WAD);
  });

  test("no fill when prices don't cross", () => {
    book.addOrder(makeOrder("seller", "SHORT", 2010n * WAD, 1n * WAD));

    const buyOrder = makeOrder("buyer", "LONG", 2000n * WAD, 1n * WAD); // bid below ask
    const { fills } = matcher.match(buyOrder);

    expect(fills).toHaveLength(0);
    // Both orders should be in the book
    expect(book.bestAsk(MARKET)).toBe(2010n * WAD);
    expect(book.bestBid(MARKET)).toBe(2000n * WAD);
  });

  test("price-time priority within same level", () => {
    // Two resting asks at same price — first in should match first
    const sell1 = makeOrder("seller1", "SHORT", 2000n * WAD, 1n * WAD);
    const sell2 = makeOrder("seller2", "SHORT", 2000n * WAD, 1n * WAD);
    sell1.receivedAt = 1000;
    sell2.receivedAt = 1001;
    book.addOrder(sell1);
    book.addOrder(sell2);

    const buyOrder = makeOrder("buyer", "LONG", 2000n * WAD, 1n * WAD);
    const { fills } = matcher.match(buyOrder);

    expect(fills[0].maker).toBe("seller1"); // first in, first matched
  });

  test("taker gets price improvement — executes at maker price", () => {
    // Resting ask at 1990, buyer's limit at 2000 — fills at 1990 (maker price)
    book.addOrder(makeOrder("seller", "SHORT", 1990n * WAD, 1n * WAD));

    const buyOrder = makeOrder("buyer", "LONG", 2000n * WAD, 1n * WAD);
    const { fills } = matcher.match(buyOrder);

    // Execution price is maker's price (1990), not taker's limit (2000)
    expect(fills[0].price).toBe(1990n * WAD);
  });

  test("sweep multiple price levels", () => {
    book.addOrder(makeOrder("s1", "SHORT", 2000n * WAD, 1n * WAD));
    book.addOrder(makeOrder("s2", "SHORT", 2001n * WAD, 1n * WAD));
    book.addOrder(makeOrder("s3", "SHORT", 2002n * WAD, 1n * WAD));

    // Big market-aggressive buy sweeps all three levels
    const bigBuy = makeOrder("buyer", "LONG", 2010n * WAD, 3n * WAD);
    const { fills } = matcher.match(bigBuy);

    expect(fills).toHaveLength(3);
    expect(fills[0].price).toBe(2000n * WAD); // best ask first
    expect(fills[1].price).toBe(2001n * WAD);
    expect(fills[2].price).toBe(2002n * WAD);
  });

  test("match result fees are non-zero", () => {
    book.addOrder(makeOrder("seller", "SHORT", 2000n * WAD, 1n * WAD));
    const { results } = matcher.match(makeOrder("buyer", "LONG", 2000n * WAD, 1n * WAD));

    expect(results[0].makerFee).toBeGreaterThan(0n);
    expect(results[0].takerFee).toBeGreaterThan(0n);
    expect(results[0].takerFee).toBeGreaterThan(results[0].makerFee); // taker pays more
  });

  test("engine nonce increments per fill", () => {
    book.addOrder(makeOrder("s1", "SHORT", 2000n * WAD, 1n * WAD));
    book.addOrder(makeOrder("s2", "SHORT", 2001n * WAD, 1n * WAD));

    const { results: r1 } = matcher.match(makeOrder("b1", "LONG", 2000n * WAD, 1n * WAD));
    const { results: r2 } = matcher.match(makeOrder("b2", "LONG", 2001n * WAD, 1n * WAD));

    expect(r2[0].nonce).toBe(r1[0].nonce + 1n);
  });
});
