// SPDX-License-Identifier: Apache-2.0
pragma solidity ^0.8.26;

/// @notice The ERC-8004 calls this standard uses (ERC-8004 is a draft; signatures as of December 2026). Not a full copy of ERC-8004.
interface IERC8004Identity {
    function getMetadata(uint256 agentId, string calldata metadataKey) external view returns (bytes memory);
    function setMetadata(uint256 agentId, string calldata metadataKey, bytes calldata metadataValue) external;
}

interface IERC8004Reputation {
    /// @dev Any address but the agent's owner or its approved operators may give feedback (ERC-8004).
    function giveFeedback(
        uint256 agentId,
        int128 value,
        uint8 valueDecimals,
        string calldata tag1,
        string calldata tag2,
        string calldata endpoint,
        string calldata feedbackURI,
        bytes32 feedbackHash
    ) external;

    function revokeFeedback(uint256 agentId, uint64 feedbackIndex) external;

    function getIdentityRegistry() external view returns (address);

    function readAllFeedback(
        uint256 agentId,
        address[] calldata clientAddresses,
        string calldata tag1,
        string calldata tag2,
        bool includeRevoked
    )
        external
        view
        returns (
            address[] memory clients,
            uint64[] memory feedbackIndexes,
            int128[] memory values,
            uint8[] memory valueDecimals,
            string[] memory tag1s,
            string[] memory tag2s,
            bool[] memory revokedStatuses
        );
}
