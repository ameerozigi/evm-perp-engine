// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console.sol";
import "../src/PerpEngine.sol";
import "../src/CollateralVault.sol";
import "../src/PositionManager.sol";
import "../src/libraries/OrderTypes.sol";
import "../src/libraries/PositionMath.sol";

/// @notice Mock oracle that returns a configurable price.
contract MockOracle is IOracle {
    uint256 public price;

    constructor(uint256 _price) { price = _price; }

    function setPrice(uint256 _price) external { price = _price; }

    function getPrice(bytes32) external view returns (uint256, uint256) {
        return (price, block.timestamp);
    }

    function getMarkPrice(bytes32) external view returns (uint256) {
        return price;
    }
}

/// @notice Mock ERC-20 collateral token.
contract MockERC20 {
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
    }

    function approve(address spender, uint256 amount) external returns (bool) {
        allowance[msg.sender][spender] = amount;
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        require(allowance[from][msg.sender] >= amount, "MockERC20: allowance");
        require(balanceOf[from] >= amount, "MockERC20: balance");
        allowance[from][msg.sender] -= amount;
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        return true;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        require(balanceOf[msg.sender] >= amount);
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

contract PerpEngineTest is Test {
    PerpEngine engine;
    CollateralVault vault;
    PositionManager posManager;
    MockOracle oracle;
    MockERC20 usdc;

    address owner   = makeAddr("owner");
    address treasury = makeAddr("treasury");
    address maker   = makeAddr("maker");
    address taker   = makeAddr("taker");

    uint256 enginePrivKey = 0xDEAD;
    address engineAddr;

    bytes32 constant ETH_USD = keccak256("ETH-USD");
    uint256 constant INITIAL_PRICE = 2000e18; // $2000

    function setUp() public {
        engineAddr = vm.addr(enginePrivKey);

        usdc = new MockERC20();
        oracle = new MockOracle(INITIAL_PRICE);

        vm.startPrank(owner);
        vault = new CollateralVault(address(usdc), owner);
        posManager = new PositionManager(owner);
        engine = new PerpEngine(
            address(vault),
            address(posManager),
            address(oracle),
            treasury,
            owner
        );
        vault.setPerpEngine(address(engine));
        posManager.setPerpEngine(address(engine));
        engine.addEngine(engineAddr);
        vm.stopPrank();

        // Fund maker and taker with USDC
        usdc.mint(maker, 10_000e18);
        usdc.mint(taker, 10_000e18);

        // Deposit into vault
        vm.prank(maker);
        usdc.approve(address(vault), type(uint256).max);
        vm.prank(maker);
        vault.deposit(10_000e18);

        vm.prank(taker);
        usdc.approve(address(vault), type(uint256).max);
        vm.prank(taker);
        vault.deposit(10_000e18);
    }

    // ── Helper ────────────────────────────────────────────────────────────────

    function buildMatchResult(uint256 price, uint256 qty)
        internal
        view
        returns (OrderTypes.MatchResult memory result)
    {
        result = OrderTypes.MatchResult({
            marketId: ETH_USD,
            maker: maker,
            taker: taker,
            makerSide: OrderTypes.Side.LONG,
            price: price,
            quantity: qty,
            makerFee: (price * qty / 1e18) * 5 / 10_000,
            takerFee: (price * qty / 1e18) * 10 / 10_000,
            timestamp: block.timestamp,
            nonce: 1
        });
    }

    function signResult(OrderTypes.MatchResult memory result, uint256 privKey)
        internal
        pure
        returns (bytes memory)
    {
        bytes32 hash = keccak256(abi.encode(result));
        bytes32 ethHash = keccak256(
            abi.encodePacked("\x19Ethereum Signed Message:\n32", hash)
        );
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(privKey, ethHash);
        return abi.encodePacked(r, s, v);
    }

    // ── Tests ─────────────────────────────────────────────────────────────────

    function test_settleTrade_happyPath() public {
        uint256 qty   = 1e18;  // 1 ETH
        uint256 price = INITIAL_PRICE;

        OrderTypes.MatchResult memory result = buildMatchResult(price, qty);
        bytes memory sig = signResult(result, enginePrivKey);

        vm.prank(engineAddr);
        engine.settleTrade(result, sig);

        // Verify maker has a LONG position token
        uint256 tokenId = posManager.positionTokenId(maker, ETH_USD, OrderTypes.Side.LONG);
        assertGt(tokenId, 0, "maker should have a position token");
        assertEq(posManager.balanceOf(maker, tokenId), 1);

        // Verify taker has a SHORT position
        uint256 takerTokenId = posManager.positionTokenId(taker, ETH_USD, OrderTypes.Side.SHORT);
        assertGt(takerTokenId, 0, "taker should have a position token");
    }

    function test_settleTrade_rejectsDuplicateResult() public {
        OrderTypes.MatchResult memory result = buildMatchResult(INITIAL_PRICE, 1e18);
        bytes memory sig = signResult(result, enginePrivKey);

        vm.prank(engineAddr);
        engine.settleTrade(result, sig);

        vm.expectRevert("PerpEngine: already settled");
        vm.prank(engineAddr);
        engine.settleTrade(result, sig);
    }

    function test_settleTrade_rejectsInvalidSig() public {
        OrderTypes.MatchResult memory result = buildMatchResult(INITIAL_PRICE, 1e18);
        // Sign with a different key
        bytes memory badSig = signResult(result, 0xBAD);

        vm.expectRevert("PerpEngine: invalid engine signature");
        vm.prank(engineAddr);
        engine.settleTrade(result, badSig);
    }

    function test_settleTrade_rejectsInsufficientMakerMargin() public {
        // Giant trade that requires more margin than maker has
        uint256 hugeQty = 100e18; // 100 ETH at $2000 = $200k notional
        OrderTypes.MatchResult memory result = buildMatchResult(INITIAL_PRICE, hugeQty);
        bytes memory sig = signResult(result, enginePrivKey);

        vm.expectRevert("PerpEngine: maker insufficient margin");
        vm.prank(engineAddr);
        engine.settleTrade(result, sig);
    }

    function test_batchSettle_settlesAllTrades() public {
        uint256 n = 5;
        OrderTypes.MatchResult[] memory results = new OrderTypes.MatchResult[](n);
        bytes[] memory sigs = new bytes[](n);

        for (uint256 i = 0; i < n; i++) {
            // Use unique nonces to avoid replay rejection
            results[i] = OrderTypes.MatchResult({
                marketId: ETH_USD,
                maker: maker,
                taker: taker,
                makerSide: OrderTypes.Side.LONG,
                price: INITIAL_PRICE,
                quantity: 0.1e18,
                makerFee: 1e14,
                takerFee: 2e14,
                timestamp: block.timestamp,
                nonce: i + 100
            });
            sigs[i] = signResult(results[i], enginePrivKey);
        }

        vm.prank(engineAddr);
        engine.batchSettle(results, sigs);
    }

    function test_batchSettle_rejectsTooLarge() public {
        uint256 n = 51; // MAX_BATCH_SIZE is 50
        OrderTypes.MatchResult[] memory results = new OrderTypes.MatchResult[](n);
        bytes[] memory sigs = new bytes[](n);

        vm.expectRevert("PerpEngine: batch too large");
        vm.prank(engineAddr);
        engine.batchSettle(results, sigs);
    }

    function test_nonEngine_cannotSettle() public {
        OrderTypes.MatchResult memory result = buildMatchResult(INITIAL_PRICE, 1e18);
        bytes memory sig = signResult(result, enginePrivKey);

        vm.expectRevert("PerpEngine: not authorized engine");
        engine.settleTrade(result, sig);
    }
}
