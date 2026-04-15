// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import "@openzeppelin/contracts/access/Ownable.sol";
import "@openzeppelin/contracts/utils/ReentrancyGuard.sol";

/// @title CollateralVault
/// @notice Per-user isolated margin vault.
///
/// Design principles:
///   - Isolated margin: each user's collateral is tracked independently.
///     A single user being liquidated cannot affect others' balances.
///   - Only the PerpEngine contract can lock and release margin. Users can
///     deposit and withdraw freely when no margin is locked.
///   - No yield on deposited collateral in this version (v2 road: integrate
///     with Aave/Compound for idle capital yield).
///
/// Access control:
///   - deposit/withdraw: any user on their own account
///   - lockMargin/releaseMargin: only PerpEngine (set at construction)
contract CollateralVault is Ownable, ReentrancyGuard {
    using SafeERC20 for IERC20;

    /// @notice The ERC-20 token used as collateral (e.g., USDC).
    IERC20 public immutable collateralToken;

    /// @notice The PerpEngine contract authorized to lock and release margin.
    address public perpEngine;

    /// @notice Deposited balance per user.
    mapping(address => uint256) public balances;

    /// @notice Margin currently locked in open positions, per user.
    mapping(address => uint256) public lockedMargin;

    event Deposited(address indexed user, uint256 amount);
    event Withdrawn(address indexed user, uint256 amount);
    event MarginLocked(address indexed user, uint256 amount, bytes32 indexed positionId);
    event MarginReleased(address indexed user, uint256 amount, bytes32 indexed positionId);

    modifier onlyPerpEngine() {
        require(msg.sender == perpEngine, "CollateralVault: not PerpEngine");
        _;
    }

    constructor(address _collateralToken, address _owner) Ownable(_owner) {
        collateralToken = IERC20(_collateralToken);
    }

    /// @notice Set the PerpEngine address. Can only be called once (owner sets
    ///         it after deployment when the PerpEngine address is known).
    function setPerpEngine(address _perpEngine) external onlyOwner {
        require(perpEngine == address(0), "CollateralVault: already set");
        require(_perpEngine != address(0), "CollateralVault: zero address");
        perpEngine = _perpEngine;
    }

    /// @notice Deposit collateral. Caller must have approved this contract first.
    function deposit(uint256 amount) external nonReentrant {
        require(amount > 0, "CollateralVault: zero amount");
        collateralToken.safeTransferFrom(msg.sender, address(this), amount);
        balances[msg.sender] += amount;
        emit Deposited(msg.sender, amount);
    }

    /// @notice Withdraw free collateral (balance minus locked margin).
    function withdraw(uint256 amount) external nonReentrant {
        require(amount > 0, "CollateralVault: zero amount");
        uint256 free = freeBalance(msg.sender);
        require(free >= amount, "CollateralVault: insufficient free balance");
        balances[msg.sender] -= amount;
        collateralToken.safeTransfer(msg.sender, amount);
        emit Withdrawn(msg.sender, amount);
    }

    /// @notice Lock margin for a new or increased position.
    ///         Called by PerpEngine on trade settlement.
    function lockMargin(address user, uint256 amount, bytes32 positionId)
        external
        onlyPerpEngine
    {
        require(freeBalance(user) >= amount, "CollateralVault: insufficient margin");
        lockedMargin[user] += amount;
        emit MarginLocked(user, amount, positionId);
    }

    /// @notice Release locked margin (on position close or partial reduction).
    ///         Called by PerpEngine when settling a trade that reduces a position.
    function releaseMargin(address user, uint256 amount, bytes32 positionId)
        external
        onlyPerpEngine
    {
        require(lockedMargin[user] >= amount, "CollateralVault: underflow");
        lockedMargin[user] -= amount;
        emit MarginReleased(user, amount, positionId);
    }

    /// @notice Transfer collateral from one user to another (used by LiquidationEngine).
    function transferCollateral(address from, address to, uint256 amount)
        external
        onlyPerpEngine
    {
        require(balances[from] >= amount, "CollateralVault: insufficient balance");
        balances[from] -= amount;
        balances[to] += amount;
    }

    /// @notice Free balance = total balance - locked margin.
    function freeBalance(address user) public view returns (uint256) {
        return balances[user] - lockedMargin[user];
    }
}
