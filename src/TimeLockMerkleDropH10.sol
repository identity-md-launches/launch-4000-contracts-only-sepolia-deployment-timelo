// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {MerkleProof} from "@openzeppelin/contracts/utils/cryptography/MerkleProof.sol";
import {BitMaps} from "@openzeppelin/contracts/utils/structs/BitMaps.sol";

/// @notice Records one claim per index during Hour 10's fixed 24-hour window.
/// @dev The caller supplies the leaf directly, and a claim needs at least one sibling: the public root
/// offered as its own leaf with an empty path is refused. The proof does not bind the index or caller.
contract TimeLockMerkleDropH10 is ReentrancyGuard {
    using BitMaps for BitMaps.BitMap;

    uint8 public constant DROP_HOUR = 10;
    uint64 public constant UNLOCK_AT = 1_798_686_000;
    uint64 public constant EXPIRES_AT = 1_798_772_400;
    bytes32 public constant MERKLE_ROOT = 0xf4ebe276429b348f4b2eb4e5d3b7d809c5155843057b693f377181bce875988e;
    address private constant OWNER = 0x293a101C65A367263141E0F354f1c6fCD190CEf3;

    struct ClaimRecord {
        address claimant;
        uint64 claimedAt;
        bytes32 leaf;
    }

    BitMaps.BitMap private _claimed;
    mapping(uint256 index => ClaimRecord) private _records;

    error NotYetUnlocked();
    error DropExpired();
    error AlreadyClaimed();
    error InvalidProof();
    error NotOwner();
    error NotExpired();
    error InvalidRecipient();
    error SweepFailed();

    event DropClaimed(
        uint8 indexed dropHour, uint256 indexed index, address indexed claimant, bytes32 leaf, uint64 claimedAt
    );
    event Swept(address indexed to, uint256 amount);

    /// @dev Deployment is independent of the time and the deploying factory.
    constructor() {}

    /// @notice Optional native ETH can only leave via sweepAfterExpiry.
    receive() external payable {}

    function owner() external pure returns (address) {
        return OWNER;
    }

    function symbol() external pure returns (string memory) {
        return "TLMD10";
    }

    function totalSupply() external pure returns (uint256) {
        return 0;
    }

    function isWindowOpen() external view returns (bool) {
        return block.timestamp >= UNLOCK_AT && block.timestamp < EXPIRES_AT;
    }

    function isClaimed(uint256 index) public view returns (bool) {
        return _claimed.get(index);
    }

    function claimRecord(uint256 index) external view returns (address claimant, bytes32 leaf, uint64 claimedAt) {
        ClaimRecord storage record = _records[index];
        return (record.claimant, record.leaf, record.claimedAt);
    }

    /// @notice Checks only the supplied hash and path. An empty path verifies the root itself,
    /// which is why claim() refuses an empty path.
    function verifyLeaf(bytes32 leaf, bytes32[] calldata proof) public pure returns (bool) {
        return MerkleProof.verify(proof, MERKLE_ROOT, leaf);
    }

    /// @notice Records the first successful caller for this index without moving any funds.
    function claim(uint256 index, bytes32 leaf, bytes32[] calldata proof) external {
        if (block.timestamp < UNLOCK_AT) revert NotYetUnlocked();
        if (block.timestamp >= EXPIRES_AT) revert DropExpired();
        if (isClaimed(index)) revert AlreadyClaimed();
        // Without a sibling the check is only leaf == MERKLE_ROOT, a value every account can read.
        if (proof.length == 0 || !verifyLeaf(leaf, proof)) revert InvalidProof();

        // The exclusive expiry bound guarantees this fits in uint64.
        uint64 claimedAt = uint64(block.timestamp);
        _claimed.set(index);
        _records[index] = ClaimRecord({claimant: msg.sender, claimedAt: claimedAt, leaf: leaf});
        emit DropClaimed(DROP_HOUR, index, msg.sender, leaf, claimedAt);
    }

    /// @notice The fixed owner may withdraw the full native balance from expiry onwards.
    function sweepAfterExpiry(address payable to) external nonReentrant {
        if (msg.sender != OWNER) revert NotOwner();
        if (block.timestamp < EXPIRES_AT) revert NotExpired();
        if (to == address(0) || to == address(this)) revert InvalidRecipient();

        uint256 amount = address(this).balance;
        if (amount == 0) return;

        emit Swept(to, amount);
        (bool success,) = to.call{value: amount}("");
        if (!success) revert SweepFailed();
    }
}
