/**
 * Shared type definitions for the off-chain matching engine.
 * These mirror the Solidity structs in OrderTypes.sol — any change to the
 * Solidity ABI encoding must be reflected here to keep signatures valid.
 */

export type Side = "LONG" | "SHORT";
export type OrderType = "LIMIT" | "MARKET" | "POST_ONLY" | "IOC";
export type OrderStatus = "OPEN" | "PARTIAL" | "FILLED" | "CANCELLED" | "EXPIRED";

export interface Order {
  id: string;         // keccak256(abi.encode(order)) — computed by engine
  marketId: string;   // hex-encoded bytes32
  trader: string;     // checksummed Ethereum address
  side: Side;
  orderType: OrderType;
  price: bigint;      // 1e18 precision
  quantity: bigint;   // 1e18 precision
  remainingQty: bigint;
  nonce: bigint;
  expiry: number;     // unix timestamp; 0 = no expiry
  signature: string;  // EIP-712 trader signature
  receivedAt: number; // engine timestamp (ms)
  status: OrderStatus;
}

export interface Fill {
  makerOrderId: string;
  takerOrderId: string;
  maker: string;
  taker: string;
  price: bigint;    // execution price
  quantity: bigint; // filled quantity
  timestamp: number;
}

export interface MatchResult {
  marketId: string;
  maker: string;
  taker: string;
  makerSide: Side;
  price: bigint;
  quantity: bigint;
  makerFee: bigint;
  takerFee: bigint;
  timestamp: number;
  nonce: bigint; // engine nonce — monotonic per market
}

export interface PriceLevel {
  price: bigint;
  orders: Order[]; // sorted by receivedAt (price-time priority)
  totalQty: bigint;
}

export interface Orderbook {
  marketId: string;
  bids: Map<bigint, PriceLevel>; // price → level; iterate descending
  asks: Map<bigint, PriceLevel>; // price → level; iterate ascending
  lastUpdatedAt: number;
}

export interface Position {
  marketId: string;
  trader: string;
  side: Side;
  size: bigint;
  entryPrice: bigint;
  margin: bigint;
  openedAt: number;
}

export interface RiskCheck {
  allowed: boolean;
  reason?: string;
  requiredMargin?: bigint;
}
