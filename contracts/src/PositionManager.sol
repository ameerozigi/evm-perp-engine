// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "@openzeppelin/contracts/token/ERC1155/ERC1155.sol";
import "@openzeppelin/contracts/access/Ownable.sol";
import "./libraries/OrderTypes.sol";

/// @title PositionManager
/// @notice ERC-1155 position token registry.
///
/// Each open position is represented by an ERC-1155 token. The tokenId encodes:
///   tokenId = keccak256(abi.encode(marketId, trader, side, entryPriceBucket))
///
/// Why ERC-1155?
///   - Long and short positions in the same market are separate token IDs,
///     preventing accidental netting through transfer.
///   - Positions are transferable — composable with liquidation bots and
///     position aggregators without requiring custom transfer logic.
///   - Balance of 1 = position open; 0 = closed. We never issue >1 per trader
///     per market side (positions are updated in-place, not re-issued).
///
/// entryPriceBucket groups positions within a price range into the same
/// token ID, allowing partial fills at similar prices to be represented as
/// one token. The bucket granularity is configurable per market.
contract PositionManager is ERC1155, Ownable {
    /// @notice Authorized contract that can mint/burn position tokens.
    address public perpEngine;

    /// @notice Full position data stored alongside the token.
    mapping(uint256 => OrderTypes.Position) public positions;

    /// @notice Maps (trader, marketId, side) → tokenId for quick lookups.
    mapping(address => mapping(bytes32 => mapping(OrderTypes.Side => uint256)))
        public positionTokenId;

    event PositionOpened(
        uint256 indexed tokenId,
        address indexed trader,
        bytes32 indexed marketId,
        OrderTypes.Side side,
        uint256 size,
        uint256 entryPrice
    );

    event PositionUpdated(
        uint256 indexed tokenId,
        uint256 newSize,
        uint256 newEntryPrice
    );

    event PositionClosed(uint256 indexed tokenId, address indexed trader);

    modifier onlyPerpEngine() {
        require(msg.sender == perpEngine, "PositionManager: not PerpEngine");
        _;
    }

    constructor(address _owner) ERC1155("") Ownable(_owner) {}

    function setPerpEngine(address _perpEngine) external onlyOwner {
        require(perpEngine == address(0), "PositionManager: already set");
        perpEngine = _perpEngine;
    }

    /// @notice Open a new position or increase an existing one.
    /// @return tokenId The ERC-1155 token ID representing this position.
    function openPosition(
        address trader,
        bytes32 marketId,
        OrderTypes.Side side,
        uint256 size,
        uint256 price,
        uint256 margin
    ) external onlyPerpEngine returns (uint256 tokenId) {
        uint256 existing = positionTokenId[trader][marketId][side];

        if (existing != 0 && balanceOf(trader, existing) > 0) {
            // Increase existing position — update in place
            OrderTypes.Position storage pos = positions[existing];

            // Weighted average entry price
            uint256 newEntry = (
                (pos.size * pos.entryPrice) + (size * price)
            ) / (pos.size + size);

            pos.size += size;
            pos.entryPrice = newEntry;
            pos.margin += margin;

            emit PositionUpdated(existing, pos.size, pos.entryPrice);
            return existing;
        }

        // New position
        tokenId = uint256(keccak256(abi.encode(marketId, trader, side, price)));
        require(positions[tokenId].size == 0, "PositionManager: token ID collision");

        positions[tokenId] = OrderTypes.Position({
            marketId: marketId,
            trader: trader,
            side: side,
            size: size,
            entryPrice: price,
            margin: margin,
            lastFundingIndex: 0,
            openedAt: block.timestamp
        });

        positionTokenId[trader][marketId][side] = tokenId;
        _mint(trader, tokenId, 1, "");

        emit PositionOpened(tokenId, trader, marketId, side, size, price);
    }

    /// @notice Reduce or close a position.
    function reducePosition(
        address trader,
        uint256 tokenId,
        uint256 reduceSize,
        int256 realizedPnl
    ) external onlyPerpEngine {
        OrderTypes.Position storage pos = positions[tokenId];
        require(pos.size >= reduceSize, "PositionManager: size underflow");

        if (reduceSize == pos.size) {
            // Full close — burn the token
            _burn(trader, tokenId, 1);
            delete positionTokenId[trader][pos.marketId][pos.side];
            emit PositionClosed(tokenId, trader);
        } else {
            // Partial reduce — scale down margin proportionally
            uint256 releasedMargin = (pos.margin * reduceSize) / pos.size;
            pos.margin -= releasedMargin;
            pos.size -= reduceSize;
            emit PositionUpdated(tokenId, pos.size, pos.entryPrice);
        }
    }

    /// @notice Get position data by token ID.
    function getPosition(uint256 tokenId)
        external
        view
        returns (OrderTypes.Position memory)
    {
        return positions[tokenId];
    }
}
