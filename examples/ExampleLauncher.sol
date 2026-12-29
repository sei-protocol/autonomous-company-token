// SPDX-License-Identifier: Apache-2.0
pragma solidity ^0.8.26;

import {ExampleToken} from "./ExampleToken.sol";
import {FeeSplitterVault} from "./FeeSplitterVault.sol";
import {LpFeeLocker, IV3PositionManager} from "./LpFeeLocker.sol";

/// @notice Example: one call deploys a vault, a token naming its identity (whose whole supply goes to `supplyRecipient`, e.g. a bonding
/// curve) and a V3 position locker. The vault's shares usually point at the identity's funding destinations. Permissionless, so a launch
/// proves nothing about its parameters: readers judge the contracts it creates, not the launcher. Not part of the standard.
contract ExampleLauncher {
    struct TokenParams {
        string name;
        string symbol;
        uint256 supply;
        address supplyRecipient;
        bytes4 identityScheme; // zero: none yet
        bytes identityId;
        address identityAdmin; // may link an identity later, once, if none is given
    }

    IV3PositionManager public immutable positionManager;

    event Launched(address indexed token, address indexed vault, address locker, address indexed admin);

    constructor(IV3PositionManager positionManager_) {
        positionManager = positionManager_;
    }

    function launch(TokenParams calldata t, FeeSplitterVault.Params calldata p)
        external
        returns (ExampleToken token, FeeSplitterVault vault, LpFeeLocker locker)
    {
        vault = new FeeSplitterVault(address(0), p);
        token = new ExampleToken(t.name, t.symbol, t.supply, t.supplyRecipient, t.identityScheme, t.identityId, t.identityAdmin);
        vault.bindToken(address(token));
        locker = new LpFeeLocker(positionManager, vault);
        emit Launched(address(token), address(vault), address(locker), p.admin);
    }
}
