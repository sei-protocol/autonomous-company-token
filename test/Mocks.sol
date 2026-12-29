// SPDX-License-Identifier: Apache-2.0
pragma solidity ^0.8.26;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IERC721Receiver} from "@openzeppelin/contracts/token/ERC721/IERC721Receiver.sol";
import {AccessControl} from "@openzeppelin/contracts/access/AccessControl.sol";
import {AccessManaged} from "@openzeppelin/contracts/access/manager/AccessManaged.sol";
import {IV3PositionManager} from "../examples/LpFeeLocker.sol";

/// @dev A plain ERC-20 with no burn. Can refuse transfers to an account and shrink a balance on its own.
contract MockToken is ERC20 {
    mapping(address => bool) public blocked;

    constructor() ERC20("Mock", "MOCK") {}

    function mint(address to, uint256 amount) external {
        _mint(to, amount);
    }

    function slash(address account, uint256 amount) external {
        _burn(account, amount);
    }

    function block_(address account) external {
        blocked[account] = true;
    }

    function _update(address from, address to, uint256 value) internal override {
        require(!blocked[to], "blocked");
        super._update(from, to, value);
    }
}

contract NoopBurnToken is ERC20 {
    constructor() ERC20("Noop", "NOOP") {}

    function mint(address to, uint256 amount) external {
        _mint(to, amount);
    }

    function burn(uint256) external {}
}

contract OwnedToken is ERC20 {
    address public owner;

    constructor(address owner_) ERC20("Owned", "OWN") {
        owner = owner_;
    }
}

contract AdminToken is ERC20, AccessControl {
    constructor(address admin_) ERC20("Admin", "ADM") {
        _grantRole(DEFAULT_ADMIN_ROLE, admin_);
    }
}

contract ManagedToken is ERC20, AccessManaged {
    constructor(address authority_) ERC20("Managed", "MGD") AccessManaged(authority_) {}
}

contract WeirdOwnerToken is ERC20, AccessControl {
    constructor(address admin_) ERC20("Weird", "WRD") {
        _grantRole(DEFAULT_ADMIN_ROLE, admin_);
    }

    function owner() external pure returns (uint256) {
        return type(uint256).max;
    }
}

/// @dev ERC-8004's identity and reputation registries, reduced to what this standard uses, with ERC-8004's rule that an agent's owner
/// may not give it feedback.
contract Mock8004 {
    struct Feedback {
        int128 value;
        uint8 valueDecimals;
        string tag1;
        string tag2;
        bool revoked;
    }

    mapping(uint256 => address) public ownerOf;
    mapping(uint256 => mapping(string => bytes)) internal _meta;
    mapping(uint256 => mapping(address => Feedback[])) internal _feedback;
    uint256 public nextId = 1;

    function register() external returns (uint256 agentId) {
        agentId = nextId++;
        ownerOf[agentId] = msg.sender;
    }

    function setMetadata(uint256 agentId, string calldata key, bytes calldata value) external {
        require(msg.sender == ownerOf[agentId], "not owner");
        _meta[agentId][key] = value;
    }

    function getMetadata(uint256 agentId, string calldata key) external view returns (bytes memory) {
        return _meta[agentId][key];
    }

    function giveFeedback(
        uint256 agentId,
        int128 value,
        uint8 valueDecimals,
        string calldata tag1,
        string calldata tag2,
        string calldata,
        string calldata,
        bytes32
    ) external {
        require(ownerOf[agentId] != address(0), "no agent");
        require(msg.sender != ownerOf[agentId], "owner may not give feedback");
        _feedback[agentId][msg.sender].push(Feedback(value, valueDecimals, tag1, tag2, false));
    }

    /// @dev ERC-8004's feedback index is 1-based.
    function revokeFeedback(uint256 agentId, uint64 feedbackIndex) external {
        _feedback[agentId][msg.sender][feedbackIndex - 1].revoked = true;
    }

    /// @dev Filters by client (required), tag1 and tag2 (empty: any); revoked feedback only with `includeRevoked`.
    function readAllFeedback(uint256 agentId, address[] calldata clients, string calldata tag1, string calldata tag2, bool includeRevoked)
        external
        view
        returns (
            address[] memory outClients,
            uint64[] memory indexes,
            int128[] memory values,
            uint8[] memory decimals,
            string[] memory tag1s,
            string[] memory tag2s,
            bool[] memory revoked
        )
    {
        uint256 n;
        for (uint256 c; c < clients.length; ++c) {
            n += _feedback[agentId][clients[c]].length;
        }
        (outClients, indexes, values, decimals) = (new address[](n), new uint64[](n), new int128[](n), new uint8[](n));
        (tag1s, tag2s, revoked) = (new string[](n), new string[](n), new bool[](n));
        uint256 k;
        for (uint256 c; c < clients.length; ++c) {
            Feedback[] storage list = _feedback[agentId][clients[c]];
            for (uint256 i; i < list.length; ++i) {
                Feedback storage f = list[i];
                if (f.revoked && !includeRevoked) continue;
                if (bytes(tag1).length != 0 && keccak256(bytes(f.tag1)) != keccak256(bytes(tag1))) continue;
                if (bytes(tag2).length != 0 && keccak256(bytes(f.tag2)) != keccak256(bytes(tag2))) continue;
                (outClients[k], indexes[k], values[k], decimals[k]) = (clients[c], uint64(i + 1), f.value, f.valueDecimals);
                (tag1s[k], tag2s[k], revoked[k]) = (f.tag1, f.tag2, f.revoked);
                ++k;
            }
        }
        assembly ("memory-safe") {
            mstore(outClients, k)
            mstore(indexes, k)
            mstore(values, k)
            mstore(decimals, k)
            mstore(tag1s, k)
            mstore(tag2s, k)
            mstore(revoked, k)
        }
    }
}

/// @dev The position manager's ownership and fee owing, reduced to what the locker calls.
contract MockV3PositionManager {
    struct Position {
        address owner;
        address token0;
        address token1;
        uint256 owed0;
        uint256 owed1;
    }

    mapping(uint256 => Position) public pos;

    function setPosition(uint256 id, address owner, address token0, address token1) external {
        pos[id] = Position(owner, token0, token1, 0, 0);
    }

    function accrue(uint256 id, uint256 amount0, uint256 amount1) external {
        pos[id].owed0 += amount0;
        pos[id].owed1 += amount1;
    }

    function positions(uint256 id)
        external
        view
        returns (uint96, address, address, address, uint24, int24, int24, uint128, uint256, uint256, uint128, uint128)
    {
        Position memory p = pos[id];
        require(p.owner != address(0), "Invalid token ID");
        return (0, address(0), p.token0, p.token1, 10_000, 0, 0, 0, 0, 0, 0, 0);
    }

    function collect(IV3PositionManager.CollectParams calldata c) external returns (uint256 a0, uint256 a1) {
        Position storage p = pos[c.tokenId];
        require(msg.sender == p.owner, "Not approved");
        a0 = p.owed0 < c.amount0Max ? p.owed0 : c.amount0Max;
        a1 = p.owed1 < c.amount1Max ? p.owed1 : c.amount1Max;
        (p.owed0, p.owed1) = (p.owed0 - a0, p.owed1 - a1);
        IERC20(p.token0).transfer(c.recipient, a0);
        IERC20(p.token1).transfer(c.recipient, a1);
    }

    function sendTo(address to, uint256 id) external returns (bytes4) {
        pos[id].owner = to;
        return IERC721Receiver(to).onERC721Received(msg.sender, address(this), id, "");
    }
}
