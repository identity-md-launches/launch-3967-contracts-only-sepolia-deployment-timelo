// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {MerkleProof} from "@openzeppelin/contracts/utils/cryptography/MerkleProof.sol";
import {BitMaps} from "@openzeppelin/contracts/utils/structs/BitMaps.sol";

/// @notice Hour 01 of the cee.wtf Secret Santa drop. Claims only record a submission.
/// @dev Proofs cover the supplied leaf alone. Neither the index nor the caller is authenticated.
contract TimeLockMerkleDropH01 is ReentrancyGuard {
    using BitMaps for BitMaps.BitMap;

    uint8 public constant DROP_HOUR = 1;
    uint64 public constant UNLOCK_AT = 1798653600;
    uint64 public constant EXPIRES_AT = 1798740000;
    bytes32 public constant MERKLE_ROOT = 0xb63505643141017e44aaae2c90ac6a857adfed5f5f2f0fc8f10414237bb3cf96;

    string public constant symbol = "TLMD01";
    uint256 public constant totalSupply = 0;

    // The launch factory creates this contract. Only the designated launch owner may sweep.
    address public constant owner = 0x293a101C65A367263141E0F354f1c6fCD190CEf3;

    struct Claim {
        address claimant;
        uint64 claimedAt;
        bytes32 leaf;
    }

    BitMaps.BitMap private _claimed;
    mapping(uint256 index => Claim) private _records;

    error NotYetUnlocked();
    error DropExpired();
    error AlreadyClaimed();
    error InvalidProof();
    error NotOwner();
    error DropNotExpired();
    error InvalidRecipient();
    error SweepFailed();

    event DropClaimed(
        uint8 indexed dropHour, uint256 indexed index, address indexed claimant, bytes32 leaf, uint64 claimedAt
    );
    event Swept(address indexed to, uint256 amount);

    /// @notice Optional native ETH can only be withdrawn by the owner after expiry.
    receive() external payable {}

    function isWindowOpen() external view returns (bool) {
        return block.timestamp >= UNLOCK_AT && block.timestamp < EXPIRES_AT;
    }

    function isClaimed(uint256 index) public view returns (bool) {
        return _claimed.get(index);
    }

    /// @notice Returns zeros for an unused index.
    function claimRecord(uint256 index) external view returns (address claimant, bytes32 leaf, uint64 claimedAt) {
        Claim storage record = _records[index];
        return (record.claimant, record.leaf, record.claimedAt);
    }

    /// @dev As with any raw MerkleProof.verify call, the root itself verifies with an empty proof.
    function verifyLeaf(bytes32 leaf, bytes32[] calldata proof) public pure returns (bool) {
        return MerkleProof.verify(proof, MERKLE_ROOT, leaf);
    }

    /// @notice Records the first successful submission per index without transferring any assets.
    function claim(uint256 index, bytes32 leaf, bytes32[] calldata proof) external {
        if (block.timestamp < UNLOCK_AT) revert NotYetUnlocked();
        if (block.timestamp >= EXPIRES_AT) revert DropExpired();
        if (isClaimed(index)) revert AlreadyClaimed();
        if (!verifyLeaf(leaf, proof)) revert InvalidProof();

        // The expiry check bounds the timestamp to less than EXPIRES_AT, a uint64.
        uint64 claimedAt = uint64(block.timestamp);
        _claimed.set(index);
        _records[index] = Claim({claimant: msg.sender, claimedAt: claimedAt, leaf: leaf});
        emit DropClaimed(DROP_HOUR, index, msg.sender, leaf, claimedAt);
    }

    /// @notice Sends the full native balance. Later deposits may be swept again.
    function sweepAfterExpiry(address payable to) external nonReentrant {
        if (msg.sender != owner) revert NotOwner();
        if (block.timestamp < EXPIRES_AT) revert DropNotExpired();
        if (to == address(0) || to == address(this)) revert InvalidRecipient();

        uint256 amount = address(this).balance;
        if (amount == 0) return;

        emit Swept(to, amount);
        (bool success,) = to.call{value: amount}("");
        if (!success) revert SweepFailed();
    }
}
