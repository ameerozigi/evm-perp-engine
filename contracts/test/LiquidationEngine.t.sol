// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "../src/LiquidationEngine.sol";
import "../src/CollateralVault.sol";
import "../src/PositionManager.sol";
import "../src/libraries/OrderTypes.sol";
import "../src/libraries/PositionMath.sol";

contract MockOracleLiq is IOracle {
    uint256 public price;
    constructor(uint256 _p) { price = _p; }
    function setPrice(uint256 _p) external { price = _p; }
    function getPrice(bytes32) external view returns (uint256, uint256) { return (price, block.timestamp); }
    function getMarkPrice(bytes32) external view returns (uint256) { return price; }
}

contract LiquidationEngineTest is Test {
    LiquidationEngine liquidator;
    CollateralVault vault;
    PositionManager posManager;
    MockOracleLiq oracle;

    address owner = makeAddr("owner");
    address trader = makeAddr("trader");
    address liqBot = makeAddr("liqBot");

    bytes32 constant ETH_USD = keccak256("ETH-USD");
    uint256 constant ENTRY_PRICE = 2000e18;

    function setUp() public {
        oracle = new MockOracleLiq(ENTRY_PRICE);

        vm.startPrank(owner);
        // Deploy with a stub USDC (address(1) for simplicity)
        vault = new CollateralVault(address(1), owner);
        posManager = new PositionManager(owner);
        liquidator = new LiquidationEngine(
            address(vault),
            address(posManager),
            address(oracle),
            owner
        );
        vm.stopPrank();
    }

    function test_healthFactor_aboveOne_whenFullyCollateralized() public view {
        OrderTypes.Position memory pos = OrderTypes.Position({
            marketId: ETH_USD,
            trader: trader,
            side: OrderTypes.Side.LONG,
            size: 1e18,          // 1 ETH
            entryPrice: ENTRY_PRICE,
            margin: 400e18,      // 20% margin (5x leverage)
            lastFundingIndex: 0,
            openedAt: block.timestamp
        });

        uint256 health = PositionMath.getHealthFactor(pos, ENTRY_PRICE, 500);
        // At entry price: PnL = 0, health = margin / maintenanceMargin
        // maintenanceMargin = 1 ETH * $2000 * 5% = $100
        // health = $400 / $100 = 4.0 (4e18)
        assertGt(health, 1e18, "should be healthy at entry");
    }

    function test_healthFactor_belowOne_atLiquidationPrice() public view {
        OrderTypes.Position memory pos = OrderTypes.Position({
            marketId: ETH_USD,
            trader: trader,
            side: OrderTypes.Side.LONG,
            size: 1e18,
            entryPrice: ENTRY_PRICE,
            margin: 110e18,  // slightly above maintenance margin
            lastFundingIndex: 0,
            openedAt: block.timestamp
        });

        // Price drops enough to trigger liquidation
        uint256 liqPrice = PositionMath.getLiquidationPrice(pos, 500);
        assertGt(ENTRY_PRICE, liqPrice, "liq price should be below entry for LONG");

        // At liquidation price, health should be ~1.0
        uint256 health = PositionMath.getHealthFactor(pos, liqPrice, 500);
        // Should be approximately 1e18 (allow small rounding)
        assertApproxEqAbs(health, 1e18, 1e15);
    }

    function test_isLiquidatable_returnsFalse_whenHealthy() public view {
        // No position exists for tokenId 999
        assertFalse(liquidator.isLiquidatable(999));
    }

    function test_liquidationPrice_long_decreasesWithHigherMargin() public pure {
        // More margin → lower liquidation price for LONG
        OrderTypes.Position memory pos1 = OrderTypes.Position({
            marketId: keccak256("X"),
            trader: address(0),
            side: OrderTypes.Side.LONG,
            size: 1e18,
            entryPrice: 1000e18,
            margin: 100e18,
            lastFundingIndex: 0,
            openedAt: 0
        });

        OrderTypes.Position memory pos2 = pos1;
        pos2.margin = 200e18;

        uint256 liq1 = PositionMath.getLiquidationPrice(pos1, 500);
        uint256 liq2 = PositionMath.getLiquidationPrice(pos2, 500);

        assertGt(liq1, liq2, "lower margin should have higher liquidation price for LONG");
    }

    function test_liquidationPrice_short_increasesWithHigherMargin() public pure {
        OrderTypes.Position memory pos1 = OrderTypes.Position({
            marketId: keccak256("X"),
            trader: address(0),
            side: OrderTypes.Side.SHORT,
            size: 1e18,
            entryPrice: 1000e18,
            margin: 100e18,
            lastFundingIndex: 0,
            openedAt: 0
        });

        OrderTypes.Position memory pos2 = pos1;
        pos2.margin = 200e18;

        uint256 liq1 = PositionMath.getLiquidationPrice(pos1, 500);
        uint256 liq2 = PositionMath.getLiquidationPrice(pos2, 500);

        assertLt(liq1, liq2, "lower margin should have lower liquidation price for SHORT");
    }

    function test_calculatePnL_long_profit() public pure {
        OrderTypes.Position memory pos = OrderTypes.Position({
            marketId: keccak256("X"),
            trader: address(0),
            side: OrderTypes.Side.LONG,
            size: 2e18,       // 2 ETH
            entryPrice: 1000e18,
            margin: 200e18,
            lastFundingIndex: 0,
            openedAt: 0
        });

        int256 pnl = PositionMath.calculatePnL(pos, 1500e18);
        // (1500 - 1000) * 2 = 1000 profit
        assertEq(pnl, 1000e18);
    }

    function test_calculatePnL_short_profit() public pure {
        OrderTypes.Position memory pos = OrderTypes.Position({
            marketId: keccak256("X"),
            trader: address(0),
            side: OrderTypes.Side.SHORT,
            size: 2e18,
            entryPrice: 1500e18,
            margin: 300e18,
            lastFundingIndex: 0,
            openedAt: 0
        });

        int256 pnl = PositionMath.calculatePnL(pos, 1000e18);
        // Short profits when price falls: (1500 - 1000) * 2 = 1000
        assertEq(pnl, 1000e18);
    }
}
