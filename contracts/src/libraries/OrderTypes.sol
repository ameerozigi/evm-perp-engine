// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @title OrderTypes
/// @notice Shared struct definitions used across PerpEngine, PositionManager,
///         and the off-chain matching engine TypeScript types.
///
/// All prices use 1e18 precision. All quantities use 1e18 precision (tokens).
/// This avoids mixed-precision arithmetic bugs — the engine and contracts
/// agree on the same scale before any math is performed.
library OrderTypes {
    /// @dev Order direction
    enum Side {
        LONG,
        SHORT
    }

    /// @dev Order type — only LIMIT supported in the CLOB; MARKET orders are
    ///      converted to aggressive limit orders by the engine before submission.
    enum OrderType {
        LIMIT,
        MARKET,
        POST_ONLY,
        IOC
    }

    /// @notice An order submitted by a trader to the off-chain engine.
    ///         Orders are signed by the trader's private key so the engine can
    ///         prove authorization when submitting fills on-chain.
    struct Order {
        bytes32 marketId;   // keccak256 market identifier
        address trader;     // order owner
        Side side;          // LONG or SHORT
        OrderType orderType;
        uint256 price;      // limit price, 1e18
        uint256 quantity;   // order size, 1e18
        uint256 nonce;      // per-account nonce, prevents replay
        uint256 expiry;     // unix timestamp; 0 = no expiry
        bytes signature;    // EIP-712 sig from trader
    }

    /// @notice A single fill — partial or full match between two orders.
    struct Fill {
        bytes32 makerOrderId; // keccak256(abi.encode(makerOrder))
        bytes32 takerOrderId;
        address maker;
        address taker;
        uint256 price;        // execution price
        uint256 quantity;     // filled quantity
        uint256 timestamp;
    }

    /// @notice The on-chain settlement payload. One MatchResult per fill (or
    ///         grouped fills at the same price, at the engine's discretion).
    ///         The engine ECDSA-signs this struct before submitting.
    struct MatchResult {
        bytes32 marketId;
        address maker;
        address taker;
        Side makerSide;    // LONG or SHORT from the maker's perspective
        uint256 price;     // execution price, 1e18
        uint256 quantity;  // filled quantity, 1e18
        uint256 makerFee;  // protocol fee charged to maker, 1e18
        uint256 takerFee;  // protocol fee charged to taker, 1e18
        uint256 timestamp; // block.timestamp at engine signing
        uint256 nonce;     // engine nonce — monotonic per market
    }

    /// @notice A trader's open position.
    struct Position {
        bytes32 marketId;
        address trader;
        Side side;
        uint256 size;         // current position size, 1e18
        uint256 entryPrice;   // average entry price, 1e18
        uint256 margin;       // locked collateral, 1e18 (in collateral token units)
        uint256 lastFundingIndex; // funding index at last settlement
        uint256 openedAt;     // timestamp
    }
}
