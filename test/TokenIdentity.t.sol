// SPDX-License-Identifier: Apache-2.0
pragma solidity ^0.8.26;

import {Test} from "forge-std/Test.sol";
import {IERC165} from "@openzeppelin/contracts/utils/introspection/IERC165.sol";
import {AccessManager} from "@openzeppelin/contracts/access/manager/AccessManager.sol";
import {ITokenIdentity, ITokenIdentityRegistry, IdentitySchemes} from "../src/ITokenIdentity.sol";
import {TokenIdentityRegistry} from "../src/TokenIdentityRegistry.sol";
import {ExampleToken} from "../examples/ExampleToken.sol";
import {FundingDestinations} from "../src/FundingDestinations.sol";
import {Strings} from "@openzeppelin/contracts/utils/Strings.sol";
import {Mock8004, MockToken, OwnedToken, AdminToken, ManagedToken, WeirdOwnerToken} from "./Mocks.sol";

contract TokenIdentityTest is Test {
    Mock8004 erc8004;
    uint256 agentId;
    address agentOwner = makeAddr("agentOwner");
    address curve = makeAddr("curve");

    function setUp() public {
        erc8004 = new Mock8004();
        vm.prank(agentOwner);
        agentId = erc8004.register();
    }

    function _id() internal view returns (bytes memory) {
        return IdentitySchemes.erc8004(block.chainid, address(erc8004), agentId);
    }

    function _token(bytes4 scheme, bytes memory id) internal returns (ExampleToken) {
        return new ExampleToken("Example", "EX", 1e27, curve, scheme, id, address(this));
    }

    // ------------------------------------------------------------------ the token

    function test_interfaceIdAndScheme() public {
        ExampleToken t = _token(IdentitySchemes.ERC8004, _id());
        bytes4 iid = type(ITokenIdentity).interfaceId;
        assertEq(iid, ITokenIdentity.identity.selector);
        assertTrue(t.supportsInterface(iid));
        assertTrue(t.supportsInterface(type(IERC165).interfaceId));
        assertFalse(t.supportsInterface(0xffffffff));
        assertEq(IdentitySchemes.ERC8004, bytes4(0x00001f44));
    }

    function test_identity_setAtDeployment_emitsAndDecodes() public {
        vm.expectEmit();
        emit ITokenIdentity.IdentityUpdated(IdentitySchemes.ERC8004, _id());
        ExampleToken t = _token(IdentitySchemes.ERC8004, _id());
        (bytes4 scheme, bytes memory id) = t.identity();
        (uint256 chainId, address registry, uint256 decodedId) = IdentitySchemes.decodeErc8004(scheme, id);
        assertEq(chainId, block.chainid);
        assertEq(registry, address(erc8004));
        assertEq(decodedId, agentId);
        assertEq(t.balanceOf(curve), 1e27);
    }

    function test_identity_noneThenLinkedOnceByTheAdmin() public {
        ExampleToken t = _token(IdentitySchemes.NONE, "");
        (bytes4 scheme, bytes memory id) = t.identity();
        assertEq(scheme, IdentitySchemes.NONE);
        assertEq(id.length, 0);

        vm.prank(makeAddr("stranger"));
        vm.expectRevert(abi.encodeWithSelector(ExampleToken.NotIdentityAdmin.selector, makeAddr("stranger")));
        t.setIdentity(IdentitySchemes.ERC8004, _id());

        vm.expectEmit(address(t));
        emit ITokenIdentity.IdentityUpdated(IdentitySchemes.ERC8004, _id());
        t.setIdentity(IdentitySchemes.ERC8004, _id());
        vm.expectRevert(ExampleToken.IdentityAlreadySet.selector);
        t.setIdentity(IdentitySchemes.ERC8004, _id());
    }

    function test_decodeErc8004_rejectsOtherSchemes() public {
        vm.expectRevert(abi.encodeWithSelector(IdentitySchemes.WrongScheme.selector, bytes4(0x12345678)));
        this.decodeExternal(0x12345678, _id());
    }

    function decodeExternal(bytes4 scheme, bytes calldata id) external pure returns (uint256, address, uint256) {
        return IdentitySchemes.decodeErc8004(scheme, id);
    }

    // ------------------------------------------------------------------ the registry

    function test_registry_whoMaySet() public {
        TokenIdentityRegistry r = new TokenIdentityRegistry();
        address owner_ = makeAddr("owner");
        OwnedToken owned = new OwnedToken(owner_);
        AdminToken adminToken = new AdminToken(owner_);
        MockToken self = new MockToken();

        vm.prank(owner_);
        vm.expectEmit(address(r));
        emit ITokenIdentityRegistry.IdentitySet(address(owned), IdentitySchemes.ERC8004, _id(), owner_);
        r.set(address(owned), IdentitySchemes.ERC8004, _id());
        (bytes4 scheme, bytes memory id) = r.identityOf(address(owned));
        assertEq(scheme, IdentitySchemes.ERC8004);
        assertEq(id, _id());

        vm.prank(owner_);
        r.set(address(adminToken), IdentitySchemes.ERC8004, _id());
        vm.prank(address(self));
        r.set(address(self), IdentitySchemes.ERC8004, _id());

        MockToken ownerless = new MockToken();
        vm.expectRevert(abi.encodeWithSelector(ITokenIdentityRegistry.NotAuthorized.selector, address(ownerless), address(this)));
        r.set(address(ownerless), IdentitySchemes.ERC8004, _id());
        vm.expectRevert(abi.encodeWithSelector(ITokenIdentityRegistry.NotAuthorized.selector, address(owned), address(this)));
        r.set(address(owned), IdentitySchemes.ERC8004, _id());
    }

    function test_registry_accessManagerAdminWithoutDelay() public {
        TokenIdentityRegistry r = new TokenIdentityRegistry();
        address managerAdmin = makeAddr("managerAdmin");
        address delayedAdmin = makeAddr("delayedAdmin");
        AccessManager manager = new AccessManager(managerAdmin);
        ManagedToken t = new ManagedToken(address(manager));
        vm.prank(managerAdmin);
        manager.grantRole(0, delayedAdmin, 1 days);

        assertTrue(r.canSet(address(t), managerAdmin));
        assertFalse(r.canSet(address(t), delayedAdmin)); // an admin whose calls wait does not count
        assertFalse(r.canSet(address(t), address(this)));
        vm.prank(managerAdmin);
        r.set(address(t), IdentitySchemes.ERC8004, _id());
    }

    function test_registry_clearAndOddAnswers() public {
        TokenIdentityRegistry r = new TokenIdentityRegistry();
        address owner_ = makeAddr("owner");
        AdminToken adminToken = new AdminToken(owner_);
        vm.startPrank(owner_);
        r.set(address(adminToken), IdentitySchemes.ERC8004, _id());
        r.set(address(adminToken), IdentitySchemes.NONE, _id()); // cleared; the id is dropped
        vm.stopPrank();
        (bytes4 scheme, bytes memory id) = r.identityOf(address(adminToken));
        assertEq(scheme, IdentitySchemes.NONE);
        assertEq(id.length, 0);

        // An owner() that is not a clean address is refused, not a revert, and the other checks still run.
        WeirdOwnerToken weird = new WeirdOwnerToken(owner_);
        assertFalse(r.canSet(address(weird), address(this)));
        assertTrue(r.canSet(address(weird), owner_));
        assertFalse(r.canSet(makeAddr("notAContract"), address(this)));
    }

    // ------------------------------------------------------------------ declared and attested destinations (the reader rule)

    using FundingDestinations for bytes;

    address constant DEPOSIT = 0x1111111111111111111111111111111111111111;
    address constant USDC_BASE = 0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913;
    address constant USDT_BASE = 0xfde4C96c8593536E31F229EA8f37b2ADa2699bb2;
    uint256 constant BASE = 8453;

    function _usdc() internal pure returns (string[] memory a) {
        a = new string[](1);
        a[0] = FundingDestinations.caip19Erc20(BASE, USDC_BASE);
    }

    function _usdcUsdt() internal pure returns (string[] memory a) {
        a = new string[](2);
        a[0] = FundingDestinations.caip19Erc20(BASE, USDC_BASE);
        a[1] = FundingDestinations.caip19Erc20(BASE, USDT_BASE);
    }

    function _payments(string[] memory assets) internal pure returns (bytes memory) {
        return FundingDestinations.encode(FundingDestinations.caip10(BASE, DEPOSIT), assets);
    }

    /// The owner declares `value` under `label` and lists `labels` in the index.
    function _declare(string memory label, bytes memory value, string[] memory labels) internal {
        vm.startPrank(agentOwner);
        erc8004.setMetadata(agentId, FundingDestinations.key(label), value);
        erc8004.setMetadata(agentId, FundingDestinations.INDEX_KEY, abi.encode(labels));
        vm.stopPrank();
    }

    function _labels(string memory a) internal pure returns (string[] memory l) {
        l = new string[](1);
        l[0] = a;
    }

    function _attest(address attester, bytes memory value, int128 verdict) internal {
        vm.prank(attester);
        erc8004.giveFeedback(agentId, verdict, 0, FundingDestinations.TAG, value.id(), "", "ipfs://file", keccak256("file"));
    }

    /// The stored-fields part of the verification rule (SPEC.md, "Verification (off chain)"): the destination under `label` counts
    /// when the index lists it, it is well formed, and, taking each trusted attester's latest feedback for the hash of its declaration
    /// (revoked included), at least one confirms and none disputes. Off chain, a confirm also needs its file (examples/offchain); a
    /// contract MUST NOT start paying on this alone (SPEC.md, "Contracts").
    function _attested(string memory label, address[] memory trusted)
        internal
        view
        returns (bool ok, string memory account, string[] memory assets)
    {
        bytes memory index = erc8004.getMetadata(agentId, FundingDestinations.INDEX_KEY);
        if (index.length == 0) return (false, account, assets);
        string[] memory labels = abi.decode(index, (string[]));
        bool listed;
        for (uint256 i; i < labels.length; ++i) {
            if (keccak256(bytes(labels[i])) == keccak256(bytes(label))) listed = true;
        }
        if (!listed) return (false, account, assets);
        bytes memory value = erc8004.getMetadata(agentId, FundingDestinations.key(label));
        if (value.length == 0) return (false, account, assets);
        (string memory acct, string[] memory accepted) = FundingDestinations.decode(value);
        if (!FundingDestinations.wellFormed(acct, accepted)) return (false, account, assets);
        (address[] memory clients, uint64[] memory indexes, int128[] memory values, uint8[] memory decimals,,, bool[] memory revoked) =
            erc8004.readAllFeedback(agentId, trusted, FundingDestinations.TAG, value.id(), true);
        bool confirmed;
        for (uint256 a; a < trusted.length; ++a) {
            // This attester's latest feedback, revoked or not: the highest feedback index. Revoking it withdraws the statement; it
            // does not bring back an earlier one.
            (bool found, uint256 at) = (false, 0);
            for (uint256 i; i < clients.length; ++i) {
                if (clients[i] == trusted[a] && (!found || indexes[i] > indexes[at])) (found, at) = (true, i);
            }
            if (!found || revoked[at]) continue;
            if (values[at] == FundingDestinations.DISPUTE) return (false, account, assets);
            if (values[at] == FundingDestinations.CONFIRM && decimals[at] == 0) confirmed = true;
        }
        if (!confirmed) return (false, account, assets);
        (account, assets, ok) = (acct, accepted, true);
    }

    function _valid(string memory label, address[] memory trusted) internal view returns (bool ok) {
        (ok,,) = _attested(label, trusted);
    }

    function _one(address a) internal pure returns (address[] memory t) {
        t = new address[](1);
        t[0] = a;
    }

    function test_destinations_encoding() public pure {
        assertEq(FundingDestinations.caip10(BASE, DEPOSIT), "eip155:8453:0x1111111111111111111111111111111111111111");
        assertEq(FundingDestinations.caip19Erc20(BASE, USDC_BASE), "eip155:8453/erc20:0x833589fcd6edb6e08f4c7c32d4f71b54bda02913");
        bytes memory v = _payments(_usdc());
        assertEq(bytes(v.id()).length, 66);
        assertEq(v.id(), Strings.toHexString(uint256(keccak256(v)), 32));
        assertEq(FundingDestinations.key("payments"), "funding-destination:payments");
    }

    function test_destinations_attestationCoversAccountAndAssets() public {
        address launchpad = makeAddr("launchpad");
        _declare("payments", _payments(_usdc()), _labels("payments"));
        _attest(launchpad, _payments(_usdc()), FundingDestinations.CONFIRM);
        (bool ok, string memory account, string[] memory assets) = _attested("payments", _one(launchpad));
        assertTrue(ok);
        assertEq(account, FundingDestinations.caip10(BASE, DEPOSIT));
        assertEq(assets.length, 1);
        assertEq(assets[0], FundingDestinations.caip19Erc20(BASE, USDC_BASE));

        // The owner adds USDT: the old attestation no longer matches until someone attests the new declaration.
        _declare("payments", _payments(_usdcUsdt()), _labels("payments"));
        assertFalse(_valid("payments", _one(launchpad)));
        _attest(launchpad, _payments(_usdcUsdt()), FundingDestinations.CONFIRM);
        assertTrue(_valid("payments", _one(launchpad)));

        // The owner swaps the address under the same label: unattested again.
        bytes memory swapped = FundingDestinations.encode(FundingDestinations.caip10(BASE, address(0xBEEF)), _usdcUsdt());
        _declare("payments", swapped, _labels("payments"));
        assertFalse(_valid("payments", _one(launchpad)));
    }

    function test_destinations_eachDestinationAttestedOnItsOwn() public {
        address launchpad = makeAddr("launchpad");
        address other = makeAddr("otherPlatform");
        string[] memory onEthereum = new string[](1);
        onEthereum[0] = FundingDestinations.caip19Erc20(1, address(0xA0b8));
        bytes memory second = FundingDestinations.encode(FundingDestinations.caip10(1, address(0x2222)), onEthereum);
        string[] memory both = new string[](2);
        (both[0], both[1]) = ("payments", "other");
        vm.prank(agentOwner);
        erc8004.setMetadata(agentId, FundingDestinations.key("other"), second);
        _declare("payments", _payments(_usdc()), both);

        _attest(launchpad, _payments(_usdc()), FundingDestinations.CONFIRM);
        _attest(other, second, FundingDestinations.CONFIRM);
        assertTrue(_valid("payments", _one(launchpad)));
        assertFalse(_valid("other", _one(launchpad))); // the launchpad said nothing about the other destination
        assertTrue(_valid("other", _one(other)));
    }

    function test_destinations_wellFormed() public pure {
        string memory acct = FundingDestinations.caip10(BASE, DEPOSIT);
        assertTrue(FundingDestinations.wellFormed(acct, _usdcUsdt()));
        assertFalse(FundingDestinations.wellFormed(acct, new string[](0)));
        string[] memory wrongChain = new string[](1);
        wrongChain[0] = FundingDestinations.caip19Erc20(1, USDC_BASE);
        assertFalse(FundingDestinations.wellFormed(acct, wrongChain));
        string[] memory prefixOnly = new string[](1);
        prefixOnly[0] = "eip155:84530/erc20:0x00"; // chain 84530, not 8453
        assertFalse(FundingDestinations.wellFormed(acct, prefixOnly));
    }

    /// A confirmed declaration that is not well formed (no assets, or assets on another chain) is not attested.
    function test_destinations_malformedDeclarationsAreNotAttested() public {
        address attester = makeAddr("attester");
        string[] memory wrongChain = new string[](1);
        wrongChain[0] = FundingDestinations.caip19Erc20(1, USDC_BASE);
        bytes[2] memory bad = [
            FundingDestinations.encode(FundingDestinations.caip10(BASE, DEPOSIT), new string[](0)),
            FundingDestinations.encode(FundingDestinations.caip10(BASE, DEPOSIT), wrongChain)
        ];
        for (uint256 i; i < bad.length; ++i) {
            _declare("payments", bad[i], _labels("payments"));
            _attest(attester, bad[i], FundingDestinations.CONFIRM);
            assertFalse(_valid("payments", _one(attester)));
        }
    }

    /// Revoking the latest feedback withdraws the statement; an earlier confirmation does not come back.
    function test_destinations_revokingTheLatestDoesNotReviveAnEarlierConfirmation() public {
        address attester = makeAddr("attester");
        _declare("payments", _payments(_usdc()), _labels("payments"));
        _attest(attester, _payments(_usdc()), FundingDestinations.CONFIRM);
        _attest(attester, _payments(_usdc()), FundingDestinations.CONFIRM); // renewed
        assertTrue(_valid("payments", _one(attester)));
        vm.prank(attester);
        erc8004.revokeFeedback(agentId, 2);
        assertFalse(_valid("payments", _one(attester)));
    }

    /// Only (100, 0) confirms and a value of 0 disputes; any other latest feedback is no statement, and still replaces an earlier one.
    function test_destinations_otherValuesAreNoStatement() public {
        address attester = makeAddr("attester");
        _declare("payments", _payments(_usdc()), _labels("payments"));
        bytes memory v = _payments(_usdc());
        _attest(attester, v, FundingDestinations.CONFIRM);
        vm.prank(attester);
        erc8004.giveFeedback(agentId, 50, 0, FundingDestinations.TAG, v.id(), "", "", bytes32(0));
        assertFalse(_valid("payments", _one(attester)));
        vm.prank(attester);
        erc8004.giveFeedback(agentId, 0, 2, FundingDestinations.TAG, v.id(), "", "", bytes32(0)); // zero, whatever the decimals
        _attest(makeAddr("other"), v, FundingDestinations.CONFIRM);
        address[] memory both = new address[](2);
        (both[0], both[1]) = (attester, makeAddr("other"));
        assertFalse(_valid("payments", both));
    }

    function test_destinations_anyoneMayAttest_readersPickWhoCounts() public {
        address launchpad = makeAddr("launchpad");
        address auditor = makeAddr("auditor");
        address stranger = makeAddr("stranger");
        _declare("payments", _payments(_usdc()), _labels("payments"));
        _attest(stranger, _payments(_usdc()), FundingDestinations.CONFIRM);

        assertFalse(_valid("payments", _one(launchpad))); // that attester said nothing
        assertTrue(_valid("payments", _one(stranger))); // a reader who trusts the stranger accepts it

        _attest(launchpad, _payments(_usdc()), FundingDestinations.CONFIRM);
        _attest(auditor, _payments(_usdc()), FundingDestinations.CONFIRM); // independent attesters for the same declaration
        address[] memory two = new address[](2);
        (two[0], two[1]) = (launchpad, auditor);
        assertTrue(_valid("payments", two));
    }

    function test_destinations_theOwnerCannotAttestItsOwn() public {
        _declare("payments", _payments(_usdc()), _labels("payments"));
        bytes memory v = _payments(_usdc());
        vm.prank(agentOwner);
        vm.expectRevert("owner may not give feedback");
        erc8004.giveFeedback(agentId, FundingDestinations.CONFIRM, 0, FundingDestinations.TAG, v.id(), "", "", bytes32(0));
    }

    function test_destinations_onlyListedLabelsCount() public {
        address launchpad = makeAddr("launchpad");
        vm.prank(agentOwner);
        erc8004.setMetadata(agentId, FundingDestinations.key("payments"), _payments(_usdc()));
        _attest(launchpad, _payments(_usdc()), FundingDestinations.CONFIRM);
        assertFalse(_valid("payments", _one(launchpad))); // declared but not in the index
        _declare("payments", _payments(_usdc()), _labels("payments"));
        assertTrue(_valid("payments", _one(launchpad)));
        _declare("payments", _payments(_usdc()), _labels("other")); // dropped from the index
        assertFalse(_valid("payments", _one(launchpad)));
    }

    function test_destinations_disputeAndRevocation() public {
        address launchpad = makeAddr("launchpad");
        address auditor = makeAddr("auditor");
        address[] memory both = new address[](2);
        (both[0], both[1]) = (launchpad, auditor);
        _declare("payments", _payments(_usdc()), _labels("payments"));

        _attest(launchpad, _payments(_usdc()), FundingDestinations.CONFIRM);
        assertTrue(_valid("payments", both));
        _attest(auditor, _payments(_usdc()), FundingDestinations.DISPUTE); // a trusted attester says it is wrong
        assertFalse(_valid("payments", both));
        assertTrue(_valid("payments", _one(launchpad))); // a reader who does not trust the auditor still accepts it

        _attest(auditor, _payments(_usdc()), FundingDestinations.CONFIRM); // its latest statement wins over its earlier dispute
        assertTrue(_valid("payments", both));

        vm.prank(launchpad);
        erc8004.revokeFeedback(agentId, 1);
        assertFalse(_valid("payments", _one(launchpad))); // withdrawn
        assertTrue(_valid("payments", both)); // the auditor still confirms
    }
}
