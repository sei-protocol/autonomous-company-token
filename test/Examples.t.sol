// SPDX-License-Identifier: Apache-2.0
pragma solidity ^0.8.26;

import {Test} from "forge-std/Test.sol";
import {IERC721Receiver} from "@openzeppelin/contracts/token/ERC721/IERC721Receiver.sol";
import {IdentitySchemes} from "../src/ITokenIdentity.sol";
import {ExampleLauncher} from "../examples/ExampleLauncher.sol";
import {ExampleToken} from "../examples/ExampleToken.sol";
import {FeeSplitterVault} from "../examples/FeeSplitterVault.sol";
import {LpFeeLocker, IV3PositionManager} from "../examples/LpFeeLocker.sol";
import {MockToken, NoopBurnToken, MockV3PositionManager} from "./Mocks.sol";

contract ExamplesTest is Test {
    MockV3PositionManager npm;
    ExampleLauncher launcher;
    MockToken quote;
    ExampleToken coin;
    FeeSplitterVault vault;
    LpFeeLocker locker;
    address business;

    address admin = makeAddr("admin");
    address protocol = makeAddr("protocol");
    address holders = makeAddr("holders");
    address curve = makeAddr("curve");
    address registry8004 = makeAddr("registry8004");

    uint64 constant DELAY = 1 days;
    uint128 constant MAX = type(uint128).max;
    uint256 constant AGENT_ID = 42;

    function setUp() public {
        npm = new MockV3PositionManager();
        launcher = new ExampleLauncher(IV3PositionManager(address(npm)));
        quote = new MockToken();
        business = makeAddr("business"); // the business's attested funding destination on this chain
        // Launched with holders only: after the protocol's 30%, everything to the holders.
        (coin, vault, locker) = launcher.launch(_token(), _params(_one(holders)));
    }

    function _id() internal view returns (bytes memory) {
        return IdentitySchemes.erc8004(block.chainid, registry8004, AGENT_ID);
    }

    function _token() internal view returns (ExampleLauncher.TokenParams memory) {
        return ExampleLauncher.TokenParams("Example", "EX", 1e27, curve, IdentitySchemes.ERC8004, _id(), admin);
    }

    function _params(FeeSplitterVault.Share[] memory s) internal view returns (FeeSplitterVault.Params memory) {
        return FeeSplitterVault.Params({admin: admin, delay: DELAY, protocol: protocol, protocolBps: 3_000, shares: s});
    }

    function _one(address a) internal pure returns (FeeSplitterVault.Share[] memory s) {
        s = new FeeSplitterVault.Share[](1);
        s[0] = FeeSplitterVault.Share(a, 10_000);
    }

    /// The business first, 50/50 with holders after the protocol's 30%: 35 / 35 / 30 overall.
    function _withBusiness() internal view returns (FeeSplitterVault.Share[] memory s) {
        s = new FeeSplitterVault.Share[](2);
        s[0] = FeeSplitterVault.Share(business, 5_000);
        s[1] = FeeSplitterVault.Share(holders, 5_000);
    }

    function _pay(uint256 amount) internal {
        quote.mint(address(vault), amount);
        vault.distribute(address(quote));
    }

    // ------------------------------------------------------------------ the launcher

    function test_launch_wiresTokenVaultAndLocker() public view {
        assertEq(vault.token(), address(coin));
        assertEq(address(locker.vault()), address(vault));
        assertEq(coin.balanceOf(curve), 1e27);
        (bytes4 scheme, bytes memory id) = coin.identity();
        assertEq(scheme, IdentitySchemes.ERC8004);
        assertEq(id, _id());
    }

    function test_bindToken_onlyDeployerOnce() public {
        vm.expectRevert(abi.encodeWithSelector(FeeSplitterVault.NotDeployer.selector, address(this)));
        vault.bindToken(address(quote));
        vm.prank(address(launcher));
        vm.expectRevert(FeeSplitterVault.TokenAlreadyBound.selector);
        vault.bindToken(address(quote));
    }

    function test_launch_rejectsBadParams() public {
        ExampleLauncher.TokenParams memory t = _token();
        vm.expectRevert(abi.encodeWithSelector(FeeSplitterVault.InvalidShareCount.selector, 0));
        launcher.launch(t, _params(new FeeSplitterVault.Share[](0)));
        vm.expectRevert(abi.encodeWithSelector(FeeSplitterVault.InvalidShareCount.selector, 9));
        launcher.launch(t, _params(new FeeSplitterVault.Share[](9)));

        FeeSplitterVault.Share[] memory s = _withBusiness();
        s[1].account = address(0);
        vm.expectRevert(abi.encodeWithSelector(FeeSplitterVault.InvalidShare.selector, 1));
        launcher.launch(t, _params(s));
        s = _withBusiness();
        s[1].bps = 4_999;
        vm.expectRevert(abi.encodeWithSelector(FeeSplitterVault.InvalidBpsTotal.selector, 9_999));
        launcher.launch(t, _params(s));

        FeeSplitterVault.Params memory p = _params(_one(holders));
        p.protocol = address(0);
        vm.expectRevert(FeeSplitterVault.InvalidProtocol.selector);
        launcher.launch(t, p);
        p = _params(_one(holders));
        p.protocolBps = 10_000;
        vm.expectRevert(FeeSplitterVault.InvalidProtocol.selector);
        launcher.launch(t, p);
        p = _params(_one(holders));
        p.delay = 59 minutes;
        vm.expectRevert(abi.encodeWithSelector(FeeSplitterVault.InvalidDelay.selector, 59 minutes));
        launcher.launch(t, p);
        p.delay = 30 days + 1;
        vm.expectRevert(abi.encodeWithSelector(FeeSplitterVault.InvalidDelay.selector, 30 days + 1));
        launcher.launch(t, p);
        p = _params(_one(holders));
        p.admin = address(0);
        vm.expectRevert(FeeSplitterVault.ZeroAdmin.selector);
        launcher.launch(t, p);
    }

    // ------------------------------------------------------------------ the split

    function test_distribute_protocolFirstThenShares() public {
        (, FeeSplitterVault v,) = launcher.launch(_token(), _params(_withBusiness()));
        quote.mint(address(v), 1_000e18);
        vm.expectEmit(address(v));
        emit FeeSplitterVault.Credited(address(quote), protocol, 300e18);
        assertEq(v.distribute(address(quote)), 1_000e18);
        assertEq(v.owed(address(quote), business), 350e18);
        assertEq(v.owed(address(quote), holders), 350e18);
        assertEq(v.distribute(address(quote)), 0); // owed amounts are not split again
    }

    function test_distribute_zeroProtocolAllowed() public {
        _pay(1_000e18);
        assertEq(vault.owed(address(quote), protocol), 300e18);
        assertEq(vault.owed(address(quote), holders), 700e18);

        FeeSplitterVault.Params memory p = _params(_one(holders));
        (p.protocol, p.protocolBps) = (address(0), 0);
        (, FeeSplitterVault v,) = launcher.launch(_token(), p);
        quote.mint(address(v), 100);
        v.distribute(address(quote));
        assertEq(v.owed(address(quote), holders), 100);
    }

    function test_distribute_ownTokenIsBurned() public {
        vm.prank(curve);
        coin.transfer(address(vault), 5e18);
        uint256 supply = coin.totalSupply();
        vm.expectEmit(address(vault));
        emit FeeSplitterVault.Burned(5e18, false);
        assertEq(vault.distribute(address(coin)), 5e18);
        assertEq(coin.totalSupply(), supply - 5e18);
    }

    function test_distribute_unburnableTokenGoesToDead() public {
        FeeSplitterVault v = new FeeSplitterVault(address(quote), _params(_one(holders)));
        quote.mint(address(v), 5e18);
        vm.expectEmit(address(v));
        emit FeeSplitterVault.Burned(5e18, true);
        v.distribute(address(quote));
        assertEq(quote.balanceOf(v.DEAD()), 5e18);
        assertEq(quote.balanceOf(address(v)), 0);
    }

    function test_distribute_burnThatBurnsNothingFallsBackToDead() public {
        NoopBurnToken t = new NoopBurnToken();
        FeeSplitterVault v = new FeeSplitterVault(address(t), _params(_one(holders)));
        t.mint(address(v), 5e18);
        vm.expectEmit(address(v));
        emit FeeSplitterVault.Burned(5e18, true);
        v.distribute(address(t));
        assertEq(t.balanceOf(v.DEAD()), 5e18);
    }

    function test_distribute_balanceBelowOwed_splitsNothingUntilMadeUp() public {
        _pay(1_000e18);
        quote.slash(address(vault), 10e18);
        assertEq(vault.distribute(address(quote)), 0);
        quote.mint(address(vault), 15e18);
        assertEq(vault.distribute(address(quote)), 5e18);
        assertEq(vault.totalOwed(address(quote)), 1_005e18);
    }

    function test_claim_paysTheAccount_anyoneMayCall_totalsKept() public {
        _pay(1_000e18);
        vm.prank(makeAddr("keeper"));
        assertEq(vault.claim(address(quote), holders), 700e18);
        assertEq(quote.balanceOf(holders), 700e18);
        assertEq(vault.claim(address(quote), holders), 0);
        _pay(100e18);
        assertEq(vault.totalCredited(address(quote), holders), 770e18);
        assertEq(vault.owed(address(quote), holders), 70e18);
    }

    function test_claim_aRefusingAccountBlocksOnlyItself() public {
        _pay(1_000e18);
        quote.block_(holders);
        vm.expectRevert("blocked");
        vault.claim(address(quote), holders);
        assertEq(vault.claim(address(quote), protocol), 300e18);
        assertEq(vault.owed(address(quote), holders), 700e18);
    }

    /// Up to 8 shares, accounts repeating: everything that arrives is credited, and claiming all of it empties the vault.
    function testFuzz_distributeAndClaim(uint256 amount, uint16 protocolBps, uint8 n, uint256 seed) public {
        amount = bound(amount, 0, 1e36);
        protocolBps = uint16(bound(protocolBps, 0, 9_999));
        n = uint8(bound(n, 1, 8));
        address[3] memory accounts = [business, holders, makeAddr("third")];
        FeeSplitterVault.Share[] memory s = new FeeSplitterVault.Share[](n);
        uint256 left = 10_000;
        for (uint256 i; i < n; ++i) {
            uint256 bps = i == n - 1 ? left : bound(uint256(keccak256(abi.encode(seed, i))), 1, left - (n - 1 - i));
            left -= bps;
            s[i] = FeeSplitterVault.Share(accounts[uint256(keccak256(abi.encode(seed, "a", i))) % 3], uint16(bps));
        }
        FeeSplitterVault.Params memory p = _params(s);
        p.protocolBps = protocolBps;
        (, FeeSplitterVault v,) = launcher.launch(_token(), p);
        address q = address(quote);
        quote.mint(address(v), amount);
        v.distribute(q);
        assertEq(v.totalOwed(q), amount);
        uint256 credited = v.owed(q, protocol);
        for (uint256 i; i < 3; ++i) {
            credited += v.owed(q, accounts[i]);
        }
        assertEq(credited, amount);
        v.claim(q, protocol);
        for (uint256 i; i < 3; ++i) {
            v.claim(q, accounts[i]);
        }
        assertEq(quote.balanceOf(address(v)), 0);
    }

    // ------------------------------------------------------------------ changing the split (delayed)

    function test_propose_appliesAfterTheDelay() public {
        vm.prank(admin);
        vault.propose(_withBusiness());
        (FeeSplitterVault.Share[] memory next, uint64 at) = vault.pending();
        assertEq(next.length, 2);
        assertEq(at, block.timestamp + DELAY);

        _pay(1_000e18); // before it is due: the old split
        assertEq(vault.owed(address(quote), business), 0);
        vm.expectRevert(abi.encodeWithSelector(FeeSplitterVault.NotDue.selector, at));
        vault.applyProposal();

        vm.warp(at);
        vm.prank(makeAddr("anyone"));
        vault.applyProposal();
        _pay(1_000e18);
        assertEq(vault.owed(address(quote), business), 350e18);
    }

    function test_distribute_appliesADueProposalFirst() public {
        vm.prank(admin);
        vault.propose(_withBusiness());
        vm.warp(block.timestamp + DELAY);
        _pay(1_000e18);
        assertEq(vault.owed(address(quote), business), 350e18);
    }

    function test_settlingDuringTheDelayKeepsTheOldSplit() public {
        npm.setPosition(5, address(locker), address(coin), address(quote));
        quote.mint(address(npm), 1_000e18);
        npm.accrue(5, 0, 1_000e18);
        vm.prank(admin);
        vault.propose(_withBusiness());
        locker.collect(5, MAX, MAX); // earned before the change: the old split
        vm.warp(block.timestamp + DELAY);
        _pay(1_000e18);
        assertEq(vault.owed(address(quote), business), 350e18);
        assertEq(vault.owed(address(quote), holders), 700e18 + 350e18);
    }

    function test_propose_onlyAdmin_oneAtATime_cancellableEvenWhenDue() public {
        vm.expectRevert(abi.encodeWithSelector(FeeSplitterVault.NotAdmin.selector, address(this)));
        vault.propose(_withBusiness());

        vm.startPrank(admin);
        vault.propose(_withBusiness());
        vm.expectRevert(FeeSplitterVault.PendingExists.selector);
        vault.propose(_one(holders));
        vm.warp(block.timestamp + DELAY);
        vault.cancel();
        vm.expectRevert(FeeSplitterVault.NoPending.selector);
        vault.cancel();
        vm.stopPrank();

        _pay(1_000e18);
        assertEq(vault.owed(address(quote), business), 0);
    }

    function test_adminTransfer_twoStep_cancelsPending() public {
        address next = makeAddr("nextAdmin");
        vm.startPrank(admin);
        vault.propose(_withBusiness());
        vault.transferAdmin(next);
        vm.stopPrank();
        vm.expectRevert(abi.encodeWithSelector(FeeSplitterVault.NotPendingAdmin.selector, address(this)));
        vault.acceptAdmin();
        vm.prank(next);
        vault.acceptAdmin();
        assertEq(vault.admin(), next);
        (, uint64 at) = vault.pending();
        assertEq(at, 0);
    }

    // ------------------------------------------------------------------ the V3 locker

    function test_locker_collectBurnsTheCoinSide_splitsTheQuote() public {
        npm.setPosition(1, address(locker), address(coin), address(quote));
        vm.prank(curve);
        coin.transfer(address(npm), 200e18);
        quote.mint(address(npm), 1_000e18);
        npm.accrue(1, 200e18, 1_000e18);
        uint256 supply = coin.totalSupply();

        vm.prank(makeAddr("anyone"));
        (uint256 a0, uint256 a1) = locker.collect(1, MAX, MAX);
        assertEq(a0, 200e18);
        assertEq(a1, 1_000e18);
        assertEq(coin.totalSupply(), supply - 200e18);
        assertEq(vault.owed(address(quote), holders), 700e18);
    }

    function test_locker_partialMaxLeavesTheRest() public {
        npm.setPosition(4, address(locker), address(quote), address(coin));
        quote.mint(address(npm), 1_000e18);
        vm.prank(curve);
        coin.transfer(address(npm), 200e18);
        npm.accrue(4, 1_000e18, 200e18);
        uint256 supply = coin.totalSupply();

        locker.collect(4, MAX, 0);
        assertEq(vault.owed(address(quote), holders), 700e18);
        assertEq(coin.totalSupply(), supply);
        locker.collect(4, MAX, MAX);
        assertEq(coin.totalSupply(), supply - 200e18);
    }

    function test_locker_onlyItsOwnPositions_onlyFromThePositionManager() public {
        npm.setPosition(2, makeAddr("someoneElse"), address(coin), address(quote));
        vm.expectRevert("Not approved");
        locker.collect(2, MAX, MAX);

        assertEq(npm.sendTo(address(locker), 3), IERC721Receiver.onERC721Received.selector);
        vm.expectRevert(abi.encodeWithSelector(LpFeeLocker.NotPositionManager.selector, address(this)));
        locker.onERC721Received(address(this), address(this), 3, "");
    }
}
