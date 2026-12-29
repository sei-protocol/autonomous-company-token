// SPDX-License-Identifier: Apache-2.0
pragma solidity ^0.8.26;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ReentrancyGuardTransient} from "@openzeppelin/contracts/utils/ReentrancyGuardTransient.sol";

/// @dev What the vault calls on its token to burn fees paid in the token itself; may be missing on an existing token.
interface IBurnable {
    function burn(uint256 amount) external;
}

/// @notice Example fee earner: splits the fees one token earns, so a share can fund the token's identity. Not part of the standard.
///
/// THE SPLIT. Every fee token it is paid, except the token itself: `protocolBps` to `protocol` (fixed at deployment), then the rest by
/// 1 to 8 shares. A share's account is usually the identity's attested funding destination (or a contract that forwards to it). The
/// vault pays a fixed account: it does not re-check the attestation, so if the destination is revoked, shares keep paying it until a
/// proposal changes them (`delay` later). Fees in the
/// token itself are burned (sent to a dead address if the token cannot burn). Amounts are credited, and each account is paid by
/// `claim`, so one account that refuses a transfer never holds up the others.
///
/// WHO CHANGES WHAT. The admin changes the shares only through a proposal that applies `delay` later, so holders see it first; it can
/// be cancelled until applied. Nobody can change the protocol share, the delay or the token.
///
/// WHICH SPLIT. Fees are split by the shares in force when they are distributed, not when they were earned: whatever is still unsplit
/// when a change applies goes by the new shares. Anyone can `distribute` (and collect positions into the vault) during the delay to
/// settle what was earned under the old shares.
contract FeeSplitterVault is ReentrancyGuardTransient {
    using SafeERC20 for IERC20;

    uint256 public constant BPS = 10_000;
    uint256 public constant MAX_SHARES = 8;
    uint64 public constant MIN_DELAY = 1 hours;
    uint64 public constant MAX_DELAY = 30 days;
    address public constant DEAD = 0x000000000000000000000000000000000000dEaD;

    struct Share {
        address account; // usually the identity's funding destination, or a forwarder to it
        uint16 bps; // of what is left after the protocol share, out of 10_000; the shares add up to 10_000
    }

    struct Params {
        address admin; // changes the shares, after `delay`
        uint64 delay;
        address protocol; // zero only with a zero `protocolBps`
        uint16 protocolBps;
        Share[] shares;
    }

    /// @notice Who may bind the token, once, when it is not given at construction (a launcher deploying both).
    address public immutable deployer;
    address public immutable protocol;
    uint16 public immutable protocolBps;
    uint64 public immutable delay;

    address public token;
    address public admin;
    address public pendingAdmin;

    Share[] internal _shares;
    Share[] internal _nextShares;
    /// @notice When the proposal applies; 0 when none is pending.
    uint64 public effectiveAt;

    /// @notice What every account is owed, per fee token: this much of the vault's balance is not split again.
    mapping(address feeToken => uint256) public totalOwed;
    mapping(address feeToken => mapping(address account => uint256)) public owed;
    /// @notice Everything ever credited to `account` in `feeToken`, claimed or not.
    mapping(address feeToken => mapping(address account => uint256)) public totalCredited;

    event TokenBound(address indexed token);
    event Credited(address indexed feeToken, address indexed account, uint256 amount);
    event Claimed(address indexed feeToken, address indexed account, uint256 amount);
    /// @dev `toDead`: the token could not burn, so it was sent to `DEAD`.
    event Burned(uint256 amount, bool toDead);
    event Proposed(Share[] shares, uint64 effectiveAt);
    event Cancelled();
    event Applied(Share[] shares);
    event AdminTransferStarted(address indexed admin, address indexed pendingAdmin);
    event AdminTransferred(address indexed previousAdmin, address indexed newAdmin);

    error InvalidShareCount(uint256 count);
    error InvalidShare(uint256 index);
    error InvalidBpsTotal(uint256 total);
    error InvalidProtocol();
    error InvalidDelay(uint64 delay);
    error ZeroAdmin();
    error NotAdmin(address caller);
    error NotPendingAdmin(address caller);
    error NotDeployer(address caller);
    error TokenAlreadyBound();
    error ZeroToken();
    error PendingExists();
    error NoPending();
    error NotDue(uint64 effectiveAt);

    /// @param token_ The token whose fees this vault splits, or zero for the deployer to bind it once with `bindToken`.
    constructor(address token_, Params memory p) {
        if (p.admin == address(0)) revert ZeroAdmin();
        if (p.delay < MIN_DELAY || p.delay > MAX_DELAY) revert InvalidDelay(p.delay);
        if (p.protocolBps >= BPS || (p.protocolBps != 0 && p.protocol == address(0))) revert InvalidProtocol();
        _setShares(p.shares);
        deployer = msg.sender;
        protocol = p.protocol;
        protocolBps = p.protocolBps;
        delay = p.delay;
        admin = p.admin;
        emit Applied(p.shares);
        if (token_ != address(0)) _bind(token_);
    }

    /// @notice Bind the token, once. Only the deployer, and only when the constructor was given none.
    function bindToken(address token_) external {
        if (msg.sender != deployer) revert NotDeployer(msg.sender);
        if (token != address(0)) revert TokenAlreadyBound();
        if (token_ == address(0)) revert ZeroToken();
        _bind(token_);
    }

    // ------------------------------------------------------------------ fees

    /// @notice Split what this vault holds of `feeToken` and has not split yet (the token itself: burn it). Anyone may call. Returns
    /// the amount split or burned.
    function distribute(address feeToken) external nonReentrant returns (uint256 amount) {
        if (effectiveAt != 0 && block.timestamp >= effectiveAt) _apply();
        // Below what is owed only for a token whose balances shrink on their own; nothing to split until that is made up.
        uint256 balance = IERC20(feeToken).balanceOf(address(this));
        uint256 reserved = totalOwed[feeToken];
        if (balance <= reserved) return 0;
        amount = balance - reserved;
        if (feeToken == token) {
            _burn(amount, balance);
            return amount;
        }
        uint256 toProtocol = (amount * protocolBps) / BPS;
        if (toProtocol != 0) _credit(feeToken, protocol, toProtocol);
        uint256 rest = amount - toProtocol;
        uint256 left = rest;
        uint256 last = _shares.length - 1;
        for (uint256 i; i <= last; ++i) {
            uint256 part = i == last ? left : (rest * _shares[i].bps) / BPS;
            left -= part;
            if (part != 0) _credit(feeToken, _shares[i].account, part);
        }
    }

    /// @notice Pay `account` all it is owed of `feeToken`. Anyone may call; only `account` is ever paid.
    function claim(address feeToken, address account) external nonReentrant returns (uint256 amount) {
        amount = owed[feeToken][account];
        if (amount == 0) return 0;
        owed[feeToken][account] = 0;
        totalOwed[feeToken] -= amount;
        emit Claimed(feeToken, account, amount);
        IERC20(feeToken).safeTransfer(account, amount);
    }

    // ------------------------------------------------------------------ shares (admin, delayed)

    /// @notice Propose the next shares, applying `delay` from now. Only the admin, with nothing pending.
    function propose(Share[] calldata shares_) external {
        _onlyAdmin();
        if (effectiveAt != 0) revert PendingExists();
        _check(shares_);
        for (uint256 i; i < shares_.length; ++i) {
            _nextShares.push(shares_[i]);
        }
        effectiveAt = uint64(block.timestamp) + delay;
        emit Proposed(shares_, effectiveAt);
    }

    /// @notice Drop the proposal, due or not, while it has not been applied. Only the admin.
    function cancel() external {
        _onlyAdmin();
        if (effectiveAt == 0) revert NoPending();
        _clearPending();
        emit Cancelled();
    }

    /// @notice Apply a due proposal. Anyone may call; `distribute` does the same before it splits.
    function applyProposal() external {
        if (effectiveAt == 0 || block.timestamp < effectiveAt) revert NotDue(effectiveAt);
        _apply();
    }

    /// @notice Offer the admin role to `newAdmin` (zero withdraws the offer). Only the admin.
    function transferAdmin(address newAdmin) external {
        _onlyAdmin();
        pendingAdmin = newAdmin;
        emit AdminTransferStarted(admin, newAdmin);
    }

    /// @notice Take the admin role. Cancels any proposal, so a new admin never inherits one.
    function acceptAdmin() external {
        if (msg.sender != pendingAdmin) revert NotPendingAdmin(msg.sender);
        emit AdminTransferred(admin, msg.sender);
        admin = msg.sender;
        pendingAdmin = address(0);
        if (effectiveAt != 0) {
            _clearPending();
            emit Cancelled();
        }
    }

    // ------------------------------------------------------------------ views

    function shares() external view returns (Share[] memory) {
        return _shares;
    }

    /// @notice The proposal and when it applies; empty and 0 when none is pending.
    function pending() external view returns (Share[] memory, uint64) {
        return (_nextShares, effectiveAt);
    }

    // ------------------------------------------------------------------ internals

    function _bind(address token_) internal {
        token = token_;
        emit TokenBound(token_);
    }

    function _burn(uint256 amount, uint256 balance) internal {
        try IBurnable(token).burn(amount) {} catch {}
        bool toDead = IERC20(token).balanceOf(address(this)) + amount > balance;
        if (toDead) IERC20(token).safeTransfer(DEAD, amount);
        emit Burned(amount, toDead);
    }

    function _credit(address feeToken, address account, uint256 amount) internal {
        owed[feeToken][account] += amount;
        totalCredited[feeToken][account] += amount;
        totalOwed[feeToken] += amount;
        emit Credited(feeToken, account, amount);
    }

    function _apply() internal {
        _setShares(_nextShares);
        _clearPending();
        emit Applied(_shares);
    }

    function _setShares(Share[] memory s) internal {
        _check(s);
        delete _shares;
        for (uint256 i; i < s.length; ++i) {
            _shares.push(s[i]);
        }
    }

    function _clearPending() internal {
        delete _nextShares;
        effectiveAt = 0;
    }

    function _onlyAdmin() internal view {
        if (msg.sender != admin) revert NotAdmin(msg.sender);
    }

    function _check(Share[] memory s) internal pure {
        if (s.length == 0 || s.length > MAX_SHARES) revert InvalidShareCount(s.length);
        uint256 total;
        for (uint256 i; i < s.length; ++i) {
            if (s[i].account == address(0) || s[i].bps == 0) revert InvalidShare(i);
            total += s[i].bps;
        }
        if (total != BPS) revert InvalidBpsTotal(total);
    }
}
