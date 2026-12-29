// SPDX-License-Identifier: Apache-2.0
pragma solidity ^0.8.26;

import {Strings} from "@openzeppelin/contracts/utils/Strings.sol";

/// @notice The names and encodings of declared funding destinations (SPEC.md, "Declared and attested funding destinations").
///
/// An ERC-8004 identity declares each destination under its own metadata key, `KEY_PREFIX + label`, whose value is
/// `encode(account, assets)`, and lists the labels under `INDEX_KEY`. An attester gives feedback with `tag1 = TAG` and
/// `tag2 = id(value)`: the hash of that exact value, so an attestation covers the account and its assets, and any change to either
/// needs a new one.
library FundingDestinations {
    /// @dev The index of labels: `abi.encode(string[] labels)`. Only listed destinations count.
    string internal constant INDEX_KEY = "funding-destinations";
    /// @dev One destination: `KEY_PREFIX + label`, e.g. `funding-destination:payments`.
    string internal constant KEY_PREFIX = "funding-destination:";
    /// @dev Feedback `tag1` for an attestation.
    string internal constant TAG = "funding-destination";
    /// @dev Feedback `value`s: the attester confirms, or disputes, that the declaration is right.
    int128 internal constant CONFIRM = 100;
    int128 internal constant DISPUTE = 0;

    /// @notice `account` is CAIP-10; each asset is CAIP-19 on the account's chain.
    function encode(string memory account, string[] memory assets) internal pure returns (bytes memory) {
        return abi.encode(account, assets);
    }

    function decode(bytes memory value) internal pure returns (string memory account, string[] memory assets) {
        return abi.decode(value, (string, string[]));
    }

    /// @notice Whether a declaration is well formed: at least one asset, and every asset on the account's chain (the asset's CAIP-19
    /// chain id, before `/`, equals the account's CAIP-10 chain id, before its last `:`).
    function wellFormed(string memory account, string[] memory assets) internal pure returns (bool) {
        if (assets.length == 0) return false;
        bytes memory acct = bytes(account);
        uint256 cut = acct.length;
        while (cut != 0 && acct[cut - 1] != ":") --cut;
        if (cut < 2) return false;
        bytes memory prefix = new bytes(cut); // "<namespace>:<reference>/" , built from "<namespace>:<reference>:"
        for (uint256 i; i < cut - 1; ++i) {
            prefix[i] = acct[i];
        }
        prefix[cut - 1] = "/";
        for (uint256 a; a < assets.length; ++a) {
            bytes memory asset = bytes(assets[a]);
            if (asset.length <= prefix.length) return false;
            for (uint256 i; i < prefix.length; ++i) {
                if (asset[i] != prefix[i]) return false;
            }
        }
        return true;
    }

    function key(string memory label) internal pure returns (string memory) {
        return string.concat(KEY_PREFIX, label);
    }

    /// @notice The attestation id of a declaration: `keccak256(value)` as a lowercase, 0x-prefixed, 64-digit hex string.
    function id(bytes memory value) internal pure returns (string memory) {
        return Strings.toHexString(uint256(keccak256(value)), 32);
    }

    /// @notice CAIP-10 for an EVM address on `chainId`.
    function caip10(uint256 chainId, address account) internal pure returns (string memory) {
        return string.concat("eip155:", Strings.toString(chainId), ":", Strings.toHexString(account));
    }

    /// @notice CAIP-19 for an ERC-20 on `chainId`.
    function caip19Erc20(uint256 chainId, address token) internal pure returns (string memory) {
        return string.concat("eip155:", Strings.toString(chainId), "/erc20:", Strings.toHexString(token));
    }
}
