// SPDX-License-Identifier: Apache-2.0
pragma solidity ^0.8.26;

import {IERC721Receiver} from "@openzeppelin/contracts/token/ERC721/IERC721Receiver.sol";
import {ReentrancyGuardTransient} from "@openzeppelin/contracts/utils/ReentrancyGuardTransient.sol";
import {FeeSplitterVault} from "./FeeSplitterVault.sol";

/// @notice The two position-manager calls the locker needs (Uniswap V3's `NonfungiblePositionManager`).
interface IV3PositionManager {
    struct CollectParams {
        uint256 tokenId;
        address recipient;
        uint128 amount0Max;
        uint128 amount1Max;
    }

    function positions(uint256 tokenId)
        external
        view
        returns (
            uint96 nonce,
            address operator,
            address token0,
            address token1,
            uint24 fee,
            int24 tickLower,
            int24 tickUpper,
            uint128 liquidity,
            uint256 feeGrowthInside0LastX128,
            uint256 feeGrowthInside1LastX128,
            uint128 tokensOwed0,
            uint128 tokensOwed1
        );

    function collect(CollectParams calldata params) external payable returns (uint256 amount0, uint256 amount1);
}

/// @notice Example: holds a token's Uniswap V3 LP positions forever and pays their fees to a `FeeSplitterVault`. Nothing here can
/// remove liquidity or move a position out, so where the fees go is exactly the vault's split. Not part of the standard.
contract LpFeeLocker is IERC721Receiver, ReentrancyGuardTransient {
    IV3PositionManager public immutable positionManager;
    FeeSplitterVault public immutable vault;

    event Collected(uint256 indexed positionId, address token0, uint256 amount0, address token1, uint256 amount1);

    error NotPositionManager(address caller);

    constructor(IV3PositionManager positionManager_, FeeSplitterVault vault_) {
        positionManager = positionManager_;
        vault = vault_;
    }

    /// @notice Collect up to `amount0Max` and `amount1Max` of `positionId`'s fees (`type(uint128).max` for all) straight into the vault
    /// and split them. Anyone may call; this locker must own the position (the position manager checks). A zero max leaves that side
    /// in the position, so a token that refuses transfers to the vault never traps the other side's fees.
    function collect(uint256 positionId, uint128 amount0Max, uint128 amount1Max)
        external
        nonReentrant
        returns (uint256 amount0, uint256 amount1)
    {
        (,, address token0, address token1,,,,,,,,) = positionManager.positions(positionId);
        (amount0, amount1) = positionManager.collect(IV3PositionManager.CollectParams(positionId, address(vault), amount0Max, amount1Max));
        emit Collected(positionId, token0, amount0, token1, amount1);
        if (amount0 != 0) vault.distribute(token0);
        if (amount1 != 0) vault.distribute(token1);
    }

    /// @notice Accepts positions sent by the position manager with `safeTransferFrom`, and no other NFT. A position minted straight to
    /// the locker arrives without this call and is held just the same.
    function onERC721Received(address, address, uint256, bytes calldata) external view returns (bytes4) {
        if (msg.sender != address(positionManager)) revert NotPositionManager(msg.sender);
        return IERC721Receiver.onERC721Received.selector;
    }
}
