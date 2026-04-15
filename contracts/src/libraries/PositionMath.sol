// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "./OrderTypes.sol";

/// @title PositionMath
/// @notice Pure math library for perpetual futures position calculations.
///         All values in 1e18 precision unless stated otherwise.
///
/// Precision strategy: we use 1e18 throughout and perform intermediate
/// calculations at 1e36 where necessary to avoid overflow, dividing back
/// down before returning. No SafeMath needed post-Solidity 0.8 — overflow
/// reverts automatically.
library PositionMath {
    uint256 internal constant WAD = 1e18;

    /// @notice Calculate unrealized PnL for an open position.
    /// @param position The position struct.
    /// @param markPrice Current mark price from the oracle, 1e18.
    /// @return pnl Signed PnL in collateral token units, 1e18.
    ///         Positive = profit, negative = loss.
    function calculatePnL(OrderTypes.Position memory position, uint256 markPrice)
        internal
        pure
        returns (int256 pnl)
    {
        if (position.size == 0) return 0;

        // priceDelta can be negative for a LONG if markPrice < entryPrice
        int256 priceDelta = int256(markPrice) - int256(position.entryPrice);

        if (position.side == OrderTypes.Side.SHORT) {
            // Short profits when price falls
            priceDelta = -priceDelta;
        }

        // pnl = size * priceDelta / WAD
        // Intermediate: size (1e18) * priceDelta (1e18) → 1e36; divide by WAD → 1e18
        pnl = (int256(position.size) * priceDelta) / int256(WAD);
    }

    /// @notice Calculate the liquidation price for a position.
    ///
    /// Liquidation occurs when:
    ///   margin + PnL < maintenanceMargin
    ///
    /// For LONG:
    ///   liquidationPrice = entryPrice - (margin - maintenanceMargin) / size
    ///
    /// For SHORT:
    ///   liquidationPrice = entryPrice + (margin - maintenanceMargin) / size
    ///
    /// @param position The open position.
    /// @param maintenanceMarginBps Maintenance margin ratio in bps (e.g., 50 = 0.5%).
    function getLiquidationPrice(
        OrderTypes.Position memory position,
        uint256 maintenanceMarginBps
    ) internal pure returns (uint256) {
        if (position.size == 0) return 0;

        uint256 maintenanceMargin = getMaintenanceMargin(position, maintenanceMarginBps);

        // margin available above maintenance
        // Underflow protected by health check before this is called
        uint256 marginAboveMaint = position.margin > maintenanceMargin
            ? position.margin - maintenanceMargin
            : 0;

        // priceMove = marginAboveMaint * WAD / size
        uint256 priceMove = (marginAboveMaint * WAD) / position.size;

        if (position.side == OrderTypes.Side.LONG) {
            return position.entryPrice > priceMove
                ? position.entryPrice - priceMove
                : 0;
        } else {
            return position.entryPrice + priceMove;
        }
    }

    /// @notice Calculate the health factor for a position.
    ///         health = (margin + PnL) / maintenanceMargin
    ///         < 1.0 (1e18) means the position is liquidatable.
    function getHealthFactor(
        OrderTypes.Position memory position,
        uint256 markPrice,
        uint256 maintenanceMarginBps
    ) internal pure returns (uint256) {
        int256 pnl = calculatePnL(position, markPrice);
        int256 equity = int256(position.margin) + pnl;

        if (equity <= 0) return 0;

        uint256 maintenanceMargin = getMaintenanceMargin(position, maintenanceMarginBps);
        if (maintenanceMargin == 0) return type(uint256).max;

        // health = equity * WAD / maintenanceMargin
        return (uint256(equity) * WAD) / maintenanceMargin;
    }

    /// @notice Calculate the required maintenance margin for a position.
    /// @param maintenanceMarginBps Maintenance margin in basis points.
    function getMaintenanceMargin(
        OrderTypes.Position memory position,
        uint256 maintenanceMarginBps
    ) internal pure returns (uint256) {
        // notional = size * entryPrice / WAD
        uint256 notional = (position.size * position.entryPrice) / WAD;
        // maintenanceMargin = notional * bps / 10000
        return (notional * maintenanceMarginBps) / 10_000;
    }

    /// @notice Calculate the initial margin required to open a position.
    /// @param price Entry price.
    /// @param quantity Position size.
    /// @param initialMarginBps Initial margin in basis points.
    function getInitialMargin(
        uint256 price,
        uint256 quantity,
        uint256 initialMarginBps
    ) internal pure returns (uint256) {
        uint256 notional = (price * quantity) / WAD;
        return (notional * initialMarginBps) / 10_000;
    }

    /// @notice Compute the updated average entry price when adding to a position.
    ///         Uses a weighted average: newAvg = (existingSize * existingPrice + addedSize * addedPrice) / totalSize
    function getUpdatedEntryPrice(
        uint256 existingSize,
        uint256 existingEntryPrice,
        uint256 addedSize,
        uint256 addedPrice
    ) internal pure returns (uint256) {
        uint256 totalSize = existingSize + addedSize;
        if (totalSize == 0) return 0;

        // Compute in WAD-scaled units
        uint256 existingNotional = (existingSize * existingEntryPrice) / WAD;
        uint256 addedNotional = (addedSize * addedPrice) / WAD;

        return ((existingNotional + addedNotional) * WAD) / totalSize;
    }
}
