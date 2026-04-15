// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @title IOracle
/// @notice Price oracle interface. Implementations include Pyth, Chainlink, and
///         the Uniswap V3 TWAP adapter used in the test suite.
interface IOracle {
    /// @notice Returns the latest price in 1e18 precision.
    /// @param marketId keccak256 identifier for the trading pair (e.g., ETH-USD).
    /// @return price Latest mark price, 18 decimals.
    /// @return updatedAt Timestamp of the price update.
    function getPrice(bytes32 marketId) external view returns (uint256 price, uint256 updatedAt);

    /// @notice Returns the mark price used for funding and liquidation calculations.
    ///         On Pyth this is the confidence-weighted price; on Chainlink it's
    ///         the aggregated answer; on the TWAP adapter it's the time-weighted price.
    function getMarkPrice(bytes32 marketId) external view returns (uint256);
}
