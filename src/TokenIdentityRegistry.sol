// SPDX-License-Identifier: Apache-2.0
pragma solidity ^0.8.26;

import {IAccessControl} from "@openzeppelin/contracts/access/IAccessControl.sol";
import {IAccessManaged} from "@openzeppelin/contracts/access/manager/IAccessManaged.sol";
import {IAccessManager} from "@openzeppelin/contracts/access/manager/IAccessManager.sol";
import {ITokenIdentityRegistry} from "./ITokenIdentity.sol";

/// @notice Identities for tokens that cannot implement `ITokenIdentity` (SPEC.md, "Tokens that cannot implement the interface"). No
/// owner, no upgrade; meant to be deployed once at the same address on every chain. A token that implements the interface is read
/// from the token, not from here.
contract TokenIdentityRegistry is ITokenIdentityRegistry {
    struct Entry {
        bytes4 scheme;
        bytes id;
    }

    mapping(address token => Entry) internal _entries;

    function identityOf(address token) external view returns (bytes4 scheme, bytes memory id) {
        Entry storage e = _entries[token];
        return (e.scheme, e.id);
    }

    function set(address token, bytes4 scheme, bytes calldata id) external {
        if (!canSet(token, msg.sender)) revert NotAuthorized(token, msg.sender);
        bytes memory stored = scheme == bytes4(0) ? bytes("") : id;
        _entries[token] = Entry(scheme, stored);
        emit IdentitySet(token, scheme, stored, msg.sender);
    }

    /// @notice True when `account` controls `token`: it is the token, the token's ERC-173 `owner()`, an account holding its
    /// AccessControl `DEFAULT_ADMIN_ROLE`, or an account holding `ADMIN_ROLE` without delay in its AccessManager `authority()`.
    /// Every call is read as raw words, so a token that answers oddly fails the check instead of reverting it.
    function canSet(address token, address account) public view returns (bool) {
        if (account == token) return true;
        (bool ok, bytes memory ret) = token.staticcall(abi.encodeWithSignature("owner()"));
        if (ok && ret.length >= 32 && abi.decode(ret, (uint256)) == uint160(account)) return true;
        (ok, ret) = token.staticcall(abi.encodeCall(IAccessControl.hasRole, (bytes32(0), account)));
        if (ok && ret.length >= 32 && abi.decode(ret, (uint256)) == 1) return true;
        (ok, ret) = token.staticcall(abi.encodeCall(IAccessManaged.authority, ()));
        if (!ok || ret.length < 32) return false;
        uint256 authority = abi.decode(ret, (uint256));
        if (authority == 0 || authority >> 160 != 0) return false;
        // forge-lint: disable-next-line(unsafe-typecast) checked just above: the top 96 bits are zero
        (ok, ret) = address(uint160(authority)).staticcall(abi.encodeCall(IAccessManager.hasRole, (0, account)));
        if (!ok || ret.length < 64) return false;
        (uint256 isMember, uint256 executionDelay) = abi.decode(ret, (uint256, uint256));
        return isMember == 1 && executionDelay == 0;
    }
}
