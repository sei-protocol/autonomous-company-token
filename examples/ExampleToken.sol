// SPDX-License-Identifier: Apache-2.0
pragma solidity ^0.8.26;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {ERC20Burnable} from "@openzeppelin/contracts/token/ERC20/extensions/ERC20Burnable.sol";
import {IERC165} from "@openzeppelin/contracts/utils/introspection/IERC165.sol";
import {ITokenIdentity} from "../src/ITokenIdentity.sol";

/// @notice Example: a fixed-supply, burnable ERC-20 that names its identity. The identity is set at deployment, or, if none was
/// given, once later by `identityAdmin`; after that it never changes. Not part of the standard.
contract ExampleToken is ERC20, ERC20Burnable, ITokenIdentity {
    address public immutable identityAdmin;

    bytes4 internal _scheme;
    bytes internal _id;

    error NotIdentityAdmin(address caller);
    error IdentityAlreadySet();
    error NoIdentity();

    constructor(
        string memory name_,
        string memory symbol_,
        uint256 supply,
        address supplyRecipient,
        bytes4 scheme_,
        bytes memory id_,
        address identityAdmin_
    ) ERC20(name_, symbol_) {
        identityAdmin = identityAdmin_;
        _mint(supplyRecipient, supply);
        if (scheme_ != bytes4(0)) _setIdentity(scheme_, id_);
    }

    function identity() external view returns (bytes4 scheme, bytes memory id) {
        return (_scheme, _id);
    }

    /// @notice Link an identity to a token launched without one. Once, by `identityAdmin`.
    function setIdentity(bytes4 scheme_, bytes calldata id_) external {
        if (msg.sender != identityAdmin) revert NotIdentityAdmin(msg.sender);
        if (_scheme != bytes4(0)) revert IdentityAlreadySet();
        if (scheme_ == bytes4(0)) revert NoIdentity();
        _setIdentity(scheme_, id_);
    }

    function supportsInterface(bytes4 interfaceId) external pure returns (bool) {
        return interfaceId == type(ITokenIdentity).interfaceId || interfaceId == type(IERC165).interfaceId;
    }

    function _setIdentity(bytes4 scheme_, bytes memory id_) internal {
        (_scheme, _id) = (scheme_, id_);
        emit IdentityUpdated(scheme_, id_);
    }
}
