// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "../libraries/OrderTypes.sol";

/// @title IPerpEngine
/// @notice Interface for the core settlement contract.
/// @dev Off-chain matching engine submits MatchResult structs signed with its
///      ECDSA key. On-chain we verify the signature, update positions, and
///      emit events. Trust model: the engine cannot steal funds — it can only
///      settle trades at prices that were agreed upon in signed order messages.
interface IPerpEngine {
    /// @notice Settle a single matched trade on-chain.
    /// @param result The match result produced by the off-chain engine.
    /// @param engineSig ECDSA signature from the authorized engine key over
    ///        keccak256(abi.encode(result)).
    function settleTrade(OrderTypes.MatchResult calldata result, bytes calldata engineSig)
        external;

    /// @notice Settle a batch of matched trades in one transaction.
    /// @dev Batch settlement is the primary path — the engine accumulates fills
    ///      and submits every N seconds or when batch reaches MAX_BATCH_SIZE.
    function batchSettle(OrderTypes.MatchResult[] calldata results, bytes[] calldata sigs)
        external;

    /// @notice Returns true if the given address is an authorized settlement engine.
    function isAuthorizedEngine(address engine) external view returns (bool);

    /// @notice Emitted on each successful trade settlement.
    event TradeSettled(
        bytes32 indexed marketId,
        address indexed maker,
        address indexed taker,
        uint256 price,
        uint256 quantity,
        int256 makerPnl,
        int256 takerPnl
    );
}
