// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "@openzeppelin/contracts/utils/cryptography/ECDSA.sol";
import "@openzeppelin/contracts/utils/cryptography/MessageHashUtils.sol";
import "@openzeppelin/contracts/access/Ownable.sol";
import "@openzeppelin/contracts/utils/ReentrancyGuard.sol";

import "./interfaces/IPerpEngine.sol";
import "./interfaces/IOracle.sol";
import "./libraries/OrderTypes.sol";
import "./libraries/PositionMath.sol";
import "./CollateralVault.sol";
import "./PositionManager.sol";

/// @title PerpEngine
/// @notice Core settlement contract for the perpetuals protocol.
///
/// # Trust Model
///
/// The off-chain matching engine is authorized (via ECDSA key) to submit
/// MatchResult structs. It can settle trades at any price — but it CANNOT:
///   - Fabricate collateral (vault balances are on-chain)
///   - Steal from positions it doesn't control
///   - Settle at a price that wasn't in the MatchResult it signed
///
/// The engine key is a hot key held by the protocol. For decentralization,
/// this can be replaced by a ZK proof of correct matching (future roadmap).
///
/// # Settlement Flow
///
/// 1. Engine submits MatchResult signed with its ECDSA key
/// 2. PerpEngine verifies the signature
/// 3. Checks both parties have sufficient margin
/// 4. Updates positions in PositionManager (open/close/reduce)
/// 5. Transfers fees to protocol treasury
/// 6. Emits TradeSettled event for indexers
contract PerpEngine is IPerpEngine, Ownable, ReentrancyGuard {
    using ECDSA for bytes32;
    using MessageHashUtils for bytes32;
    using PositionMath for OrderTypes.Position;

    CollateralVault public immutable vault;
    PositionManager public immutable positionManager;
    IOracle public oracle;

    /// @notice Initial margin ratio in bps. 1000 = 10% (10x leverage max).
    uint256 public initialMarginBps = 1000;
    /// @notice Maintenance margin ratio in bps. Below this → liquidatable.
    uint256 public maintenanceMarginBps = 500;
    /// @notice Fee charged to takers in bps.
    uint256 public takerFeeBps = 10;
    /// @notice Fee charged to makers in bps (rebate in future; flat fee for now).
    uint256 public makerFeeBps = 5;
    /// @notice Protocol fee treasury.
    address public treasury;

    /// @notice Authorized settlement engines.
    mapping(address => bool) public authorizedEngines;

    /// @notice Replay protection: keccak256(abi.encode(result)) → settled.
    mapping(bytes32 => bool) public settledResults;

    uint256 public constant MAX_BATCH_SIZE = 50;

    modifier onlyEngine() {
        require(authorizedEngines[msg.sender], "PerpEngine: not authorized engine");
        _;
    }

    constructor(
        address _vault,
        address _positionManager,
        address _oracle,
        address _treasury,
        address _owner
    ) Ownable(_owner) {
        vault = CollateralVault(_vault);
        positionManager = PositionManager(_positionManager);
        oracle = IOracle(_oracle);
        treasury = _treasury;
    }

    // ── Engine authorization ─────────────────────────────────────────────────

    function addEngine(address engine) external onlyOwner {
        authorizedEngines[engine] = true;
    }

    function removeEngine(address engine) external onlyOwner {
        authorizedEngines[engine] = false;
    }

    function isAuthorizedEngine(address engine) external view returns (bool) {
        return authorizedEngines[engine];
    }

    // ── Settlement ───────────────────────────────────────────────────────────

    /// @inheritdoc IPerpEngine
    function settleTrade(
        OrderTypes.MatchResult calldata result,
        bytes calldata engineSig
    ) external nonReentrant onlyEngine {
        _settleSingle(result, engineSig);
    }

    /// @inheritdoc IPerpEngine
    function batchSettle(
        OrderTypes.MatchResult[] calldata results,
        bytes[] calldata sigs
    ) external nonReentrant onlyEngine {
        require(results.length <= MAX_BATCH_SIZE, "PerpEngine: batch too large");
        require(results.length == sigs.length, "PerpEngine: length mismatch");

        for (uint256 i = 0; i < results.length; i++) {
            _settleSingle(results[i], sigs[i]);
        }
    }

    function _settleSingle(
        OrderTypes.MatchResult calldata result,
        bytes calldata engineSig
    ) internal {
        // ── Signature verification ────────────────────────────────────────
        bytes32 digest = keccak256(abi.encode(result)).toEthSignedMessageHash();
        address signer = digest.recover(engineSig);
        require(authorizedEngines[signer], "PerpEngine: invalid engine signature");

        // ── Replay protection ─────────────────────────────────────────────
        bytes32 resultId = keccak256(abi.encode(result));
        require(!settledResults[resultId], "PerpEngine: already settled");
        settledResults[resultId] = true;

        // ── Margin validation ─────────────────────────────────────────────
        uint256 makerMargin = PositionMath.getInitialMargin(
            result.price, result.quantity, initialMarginBps
        );
        uint256 takerMargin = PositionMath.getInitialMargin(
            result.price, result.quantity, initialMarginBps
        );

        require(
            vault.freeBalance(result.maker) >= makerMargin + result.makerFee,
            "PerpEngine: maker insufficient margin"
        );
        require(
            vault.freeBalance(result.taker) >= takerMargin + result.takerFee,
            "PerpEngine: taker insufficient margin"
        );

        // ── Fee collection ────────────────────────────────────────────────
        // Deduct fees from free balance by reducing their tracked balance
        // (treasury receives them; we transfer from vault balance accounting)
        vault.transferCollateral(result.maker, treasury, result.makerFee);
        vault.transferCollateral(result.taker, treasury, result.takerFee);

        // ── Position updates ──────────────────────────────────────────────
        bytes32 posId = keccak256(abi.encode(result.marketId, result.maker));

        // Maker
        positionManager.openPosition(
            result.maker,
            result.marketId,
            result.makerSide,
            result.quantity,
            result.price,
            makerMargin
        );
        vault.lockMargin(result.maker, makerMargin, posId);

        // Taker takes the opposite side
        OrderTypes.Side takerSide = result.makerSide == OrderTypes.Side.LONG
            ? OrderTypes.Side.SHORT
            : OrderTypes.Side.LONG;

        positionManager.openPosition(
            result.taker,
            result.marketId,
            takerSide,
            result.quantity,
            result.price,
            takerMargin
        );
        vault.lockMargin(result.taker, takerMargin, posId);

        emit TradeSettled(
            result.marketId,
            result.maker,
            result.taker,
            result.price,
            result.quantity,
            0, // realized PnL on open is 0; emitted on close
            0
        );
    }
}
