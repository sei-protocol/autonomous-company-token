// SPDX-License-Identifier: Apache-2.0
pragma solidity ^0.8.26;

import {IERC165} from "@openzeppelin/contracts/utils/introspection/IERC165.sol";

/// @notice A token names the identity it belongs to (SPEC.md, "Token identity"). Detected with ERC-165.
interface ITokenIdentity is IERC165 {
    /// @dev At deployment if an identity is set, and on every change.
    event IdentityUpdated(bytes4 indexed scheme, bytes id);

    /// @notice The identity this token belongs to. `scheme` says how to read `id`; `IdentitySchemes.NONE` (zero) means none.
    function identity() external view returns (bytes4 scheme, bytes memory id);
}

/// @notice The same link for a token that cannot implement `ITokenIdentity`, set by whoever controls the token.
interface ITokenIdentityRegistry {
    event IdentitySet(address indexed token, bytes4 indexed scheme, bytes id, address setBy);

    error NotAuthorized(address token, address caller);

    function identityOf(address token) external view returns (bytes4 scheme, bytes memory id);

    /// @notice Set (or, with scheme `NONE`, clear) `token`'s identity.
    function set(address token, bytes4 scheme, bytes calldata id) external;
}

/// @notice The identity schemes this version defines, and the one canonical encoding of each.
library IdentitySchemes {
    /// @dev No identity. `id` is empty.
    bytes4 internal constant NONE = 0x00000000;
    /// @dev An ERC-8004 agent. `id` = `abi.encode(uint256 chainId, address identityRegistry, uint256 agentId)`.
    bytes4 internal constant ERC8004 = bytes4(uint32(8004));

    error WrongScheme(bytes4 scheme);

    function erc8004(uint256 chainId, address identityRegistry, uint256 agentId) internal pure returns (bytes memory) {
        return abi.encode(chainId, identityRegistry, agentId);
    }

    function decodeErc8004(bytes4 scheme, bytes memory id)
        internal
        pure
        returns (uint256 chainId, address identityRegistry, uint256 agentId)
    {
        if (scheme != ERC8004) revert WrongScheme(scheme);
        return abi.decode(id, (uint256, address, uint256));
    }
}
