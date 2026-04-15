// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import "@openzeppelin/contracts/access/Ownable.sol";

import "./interfaces/IOracle.sol";
import "./libraries/OrderTypes.sol";
import "./libraries/PositionMath.sol";
import "./CollateralVault.sol";
import "./PositionManager.sol";

/// @title LiquidationEngine
/// @notice Permissionless liquidation contract.
///
/// Anyone can call liquidate() if a position's health factor drops below 1.0
/// (maintenance margin threshold). The liquidator receives a fee from the
/// remaining collateral as incentive.
///
/// Liquidation process:
///   1. Verify health factor < 1.0 using the mark price from the oracle
///   2. Close the position in PositionManager
///   3. Release locked margin in CollateralVault
///   4. Subtract realized loss from margin
///   5. Pay liquidator fee from remaining margin
///   6. Return residual to user (if any)
///
/// Why permissionless?
/// Requiring a specific liquidator introduces liveness risk — if the
/// designated liquidator is offline during a large drawdown, the protocol
/// accumulates bad debt. A permissionless model with fee incentive ensures
/// liquidations happen even in adversarial conditions.
contract LiquidationEngine is ReentrancyGuard, Ownable {
    using PositionMath for OrderTypes.Position;

    CollateralVault public immutable vault;
    PositionManager public immutable positionManager;
    IOracle public oracle;

    uint256 public maintenanceMarginBps = 500;  // 5%
    uint256 public liquidationFeeBps    = 50;   // 0.5% of notional to liquidator

    event Liquidated(
        uint256 indexed tokenId,
        address indexed trader,
        address indexed liquidator,
        uint256 size,
        uint256 markPrice,
        uint256 liquidatorFee,
        int256 pnl
    );

    constructor(
        address _vault,
        address _positionManager,
        address _oracle,
        address _owner
    ) Ownable(_owner) {
        vault = CollateralVault(_vault);
        positionManager = PositionManager(_positionManager);
        oracle = IOracle(_oracle);
    }

    /// @notice Liquidate an undercollateralized position.
    /// @param trader The address of the position owner.
    /// @param tokenId ERC-1155 token ID of the position.
    function liquidate(address trader, uint256 tokenId) external nonReentrant {
        OrderTypes.Position memory pos = positionManager.getPosition(tokenId);
        require(pos.size > 0, "LiquidationEngine: position not found");
        require(pos.trader == trader, "LiquidationEngine: wrong trader");

        uint256 markPrice = oracle.getMarkPrice(pos.marketId);

        // Health factor check — must be below 1.0 (1e18)
        uint256 health = PositionMath.getHealthFactor(pos, markPrice, maintenanceMarginBps);
        require(health < 1e18, "LiquidationEngine: position healthy");

        // Calculate PnL at current mark price
        int256 pnl = PositionMath.calculatePnL(pos, markPrice);

        // Realized loss: clamp to margin (we never take more than the deposit)
        int256 loss = pnl < 0 ? -pnl : int256(0);
        uint256 remainingMargin = loss >= int256(pos.margin)
            ? 0
            : pos.margin - uint256(loss);

        // Liquidator fee: % of position notional
        uint256 notional = (pos.size * markPrice) / 1e18;
        uint256 liquidatorFee = (notional * liquidationFeeBps) / 10_000;

        // Ensure fee doesn't exceed remaining margin (bad debt scenario)
        if (liquidatorFee > remainingMargin) {
            liquidatorFee = remainingMargin;
        }

        uint256 residualToTrader = remainingMargin > liquidatorFee
            ? remainingMargin - liquidatorFee
            : 0;

        // ── State updates (checks-effects-interactions pattern) ───────────

        // Release locked margin before transfers
        vault.releaseMargin(trader, pos.margin, bytes32(tokenId));

        // Pay liquidator from vault balance
        if (liquidatorFee > 0) {
            vault.transferCollateral(trader, msg.sender, liquidatorFee);
        }

        // Residual back to trader (if any — often zero in full liquidation)
        // residualToTrader stays in trader's vault balance; no transfer needed
        // since we reduced their balance by loss only, not the full margin

        // Close position (burns ERC-1155 token)
        positionManager.reducePosition(trader, tokenId, pos.size, pnl);

        emit Liquidated(
            tokenId,
            trader,
            msg.sender,
            pos.size,
            markPrice,
            liquidatorFee,
            pnl
        );
    }

    /// @notice Returns true if a position is currently liquidatable.
    function isLiquidatable(uint256 tokenId) external view returns (bool) {
        OrderTypes.Position memory pos = positionManager.getPosition(tokenId);
        if (pos.size == 0) return false;
        uint256 markPrice = oracle.getMarkPrice(pos.marketId);
        uint256 health = PositionMath.getHealthFactor(pos, markPrice, maintenanceMarginBps);
        return health < 1e18;
    }

    function setOracle(address _oracle) external onlyOwner {
        oracle = IOracle(_oracle);
    }

    function setLiquidationFeeBps(uint256 _feeBps) external onlyOwner {
        require(_feeBps <= 200, "LiquidationEngine: fee too high"); // max 2%
        liquidationFeeBps = _feeBps;
    }
}
