// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {TimeLockMerkleDropH01} from "../src/TimeLockMerkleDropH01.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";

interface Vm {
    function warp(uint256 timestamp) external;
    function prank(address sender) external;
    function deal(address account, uint256 balance) external;
    function etch(address target, bytes calldata code) external;
    function expectRevert(bytes4 selector) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

/// @dev Called at the owner's address so access control alone cannot stop the nested sweep.
contract ReenteringOwner {
    bytes4 public nestedError;

    receive() external payable {
        TimeLockMerkleDropH01 vault = TimeLockMerkleDropH01(payable(msg.sender));
        try vault.sweepAfterExpiry(payable(address(0xCAFE))) {
            revert("nested sweep succeeded");
        } catch (bytes memory reason) {
            nestedError = bytes4(reason);
        }
    }
}

contract TimeLockMerkleDropH01Test {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    uint64 private constant OPEN = 1798653600;
    uint64 private constant CLOSE = 1798740000;
    bytes32 private constant ROOT = 0xb63505643141017e44aaae2c90ac6a857adfed5f5f2f0fc8f10414237bb3cf96;
    address private constant OWNER = 0x293a101C65A367263141E0F354f1c6fCD190CEf3;
    address private constant ALICE = address(0xA11CE);
    address private constant BOB = address(0xB0B);

    TimeLockMerkleDropH01 private drop;

    function setUp() public {
        drop = new TimeLockMerkleDropH01();
    }

    function testLaunchParameters() public view {
        assert(drop.DROP_HOUR() == 1);
        assert(drop.UNLOCK_AT() == OPEN);
        assert(drop.EXPIRES_AT() == CLOSE);
        assert(drop.EXPIRES_AT() - drop.UNLOCK_AT() == 1 days);
        assert(drop.MERKLE_ROOT() == ROOT);
        assert(drop.owner() == OWNER);
        assert(keccak256(bytes(drop.symbol())) == keccak256("TLMD01"));
        assert(drop.totalSupply() == 0);
        _assertUnused(0);
    }

    function testFuzz_Create2DeploymentDoesNotDependOnTime(uint256 timestamp) public {
        vm.warp(timestamp);
        TimeLockMerkleDropH01 deployed = new TimeLockMerkleDropH01{salt: bytes32(timestamp)}();
        assert(deployed.owner() == OWNER);
        assert(deployed.isWindowOpen() == (timestamp >= OPEN && timestamp < CLOSE));
    }

    function testOneSecondBeforeOpen() public {
        vm.warp(OPEN - 1);
        assert(!drop.isWindowOpen());
        assert(drop.verifyLeaf(ROOT, new bytes32[](0)));
        vm.expectRevert(TimeLockMerkleDropH01.NotYetUnlocked.selector);
        drop.claim(0, ROOT, new bytes32[](0));
        vm.expectRevert(TimeLockMerkleDropH01.NotYetUnlocked.selector);
        drop.claim(0, bytes32(0), new bytes32[](0));
        _assertUnused(0);
    }

    function testClaimAtOpenEmitsRecordWithoutMovingETH() public {
        _deposit(1 ether);
        vm.warp(OPEN);
        assert(drop.isWindowOpen());
        vm.expectEmit(true, true, true, true, address(drop));
        emit TimeLockMerkleDropH01.DropClaimed(1, 42, ALICE, ROOT, OPEN);
        vm.prank(ALICE);
        drop.claim(42, ROOT, new bytes32[](0));
        _assertRecord(42, ALICE, OPEN);
        assert(address(drop).balance == 1 ether);
        assert(drop.totalSupply() == 0);
    }

    function testClaimAtLastSecondAndRevertAtExpiry() public {
        vm.warp(CLOSE - 1);
        assert(drop.isWindowOpen());
        vm.prank(ALICE);
        drop.claim(255, ROOT, new bytes32[](0));
        _assertRecord(255, ALICE, CLOSE - 1);

        vm.warp(CLOSE);
        assert(!drop.isWindowOpen());
        vm.expectRevert(TimeLockMerkleDropH01.DropExpired.selector);
        drop.claim(256, ROOT, new bytes32[](0));
        // Expiry also takes precedence over duplicate index and proof errors.
        vm.expectRevert(TimeLockMerkleDropH01.DropExpired.selector);
        drop.claim(255, bytes32(0), new bytes32[](0));
        _assertUnused(256);
        _assertRecord(255, ALICE, CLOSE - 1);
    }

    function testDuplicateCannotOverwriteClaimEvenWithDifferentCallerOrLeaf() public {
        vm.warp(OPEN);
        vm.prank(ALICE);
        drop.claim(7, ROOT, new bytes32[](0));
        vm.warp(OPEN + 1);
        vm.expectRevert(TimeLockMerkleDropH01.AlreadyClaimed.selector);
        vm.prank(ALICE);
        drop.claim(7, ROOT, new bytes32[](0));
        vm.expectRevert(TimeLockMerkleDropH01.AlreadyClaimed.selector);
        vm.prank(BOB);
        drop.claim(7, bytes32(0), new bytes32[](0));
        _assertRecord(7, ALICE, OPEN);
    }

    function testInvalidLeafAndExtraSiblingLeaveIndexAvailable() public {
        vm.warp(OPEN);
        bytes32[] memory proof = new bytes32[](1);
        proof[0] = keccak256("extra sibling");
        assert(!drop.verifyLeaf(ROOT, proof));
        vm.expectRevert(TimeLockMerkleDropH01.InvalidProof.selector);
        drop.claim(8, ROOT, proof);
        assert(!drop.verifyLeaf(bytes32(0), new bytes32[](0)));
        vm.expectRevert(TimeLockMerkleDropH01.InvalidProof.selector);
        drop.claim(8, bytes32(0), new bytes32[](0));
        _assertUnused(8);
        drop.claim(8, ROOT, new bytes32[](0));
        _assertRecord(8, address(this), OPEN);
    }

    // The specified raw-leaf verifier accepts (ROOT, []). Index is the only replay key.
    function testSameProofAcrossBitmapBoundariesAndCallers() public {
        vm.warp(OPEN);
        uint256[4] memory indices = [uint256(0), 255, 256, type(uint256).max];
        for (uint256 i; i < indices.length; ++i) {
            _assertUnused(indices[i]);
            vm.prank(i % 2 == 0 ? ALICE : BOB);
            drop.claim(indices[i], ROOT, new bytes32[](0));
        }
        for (uint256 i; i < indices.length; ++i) {
            _assertRecord(indices[i], i % 2 == 0 ? ALICE : BOB, OPEN);
        }
        _assertUnused(1);
        _assertUnused(254);
        _assertUnused(257);
        _assertUnused(type(uint256).max - 1);
    }

    function testFuzz_ClaimInsideWindow(uint256 index, address claimant, uint64 offset) public {
        uint64 timestamp = OPEN + (offset % 1 days);
        vm.warp(timestamp);
        assert(drop.isWindowOpen());
        vm.prank(claimant);
        drop.claim(index, ROOT, new bytes32[](0));
        _assertRecord(index, claimant, timestamp);
        _assertUnused(index ^ 1); // another bit in the same word
        _assertUnused(index ^ 256); // same bit in an adjacent word
        vm.expectRevert(TimeLockMerkleDropH01.AlreadyClaimed.selector);
        drop.claim(index, ROOT, new bytes32[](0));
    }

    function testOwnerCanOnlySweepFromExpiryOnward() public {
        _deposit(2 ether);
        vm.warp(OPEN - 1);
        vm.expectRevert(TimeLockMerkleDropH01.DropNotExpired.selector);
        vm.prank(OWNER);
        drop.sweepAfterExpiry(payable(BOB));
        vm.warp(CLOSE - 1);
        vm.expectRevert(TimeLockMerkleDropH01.DropNotExpired.selector);
        vm.prank(OWNER);
        drop.sweepAfterExpiry(payable(BOB));
        vm.warp(CLOSE);
        // Even the contract that deployed the vault has no sweep right.
        vm.expectRevert(TimeLockMerkleDropH01.NotOwner.selector);
        drop.sweepAfterExpiry(payable(BOB));
        assert(address(drop).balance == 2 ether);

        uint256 beforeBalance = BOB.balance;
        vm.expectEmit(true, false, false, true, address(drop));
        emit TimeLockMerkleDropH01.Swept(BOB, 2 ether);
        vm.prank(OWNER);
        drop.sweepAfterExpiry(payable(BOB));
        assert(address(drop).balance == 0);
        assert(BOB.balance == beforeBalance + 2 ether);
    }

    function testEmptySweepSkipsRecipientCall() public {
        vm.warp(CLOSE);
        // A call to this contract would revert even with zero value.
        vm.prank(OWNER);
        drop.sweepAfterExpiry(payable(address(this)));
    }

    function testInvalidOrRejectingRecipientPreservesBalanceForRetry() public {
        _deposit(1 ether);
        vm.warp(CLOSE);
        vm.expectRevert(TimeLockMerkleDropH01.InvalidRecipient.selector);
        vm.prank(OWNER);
        drop.sweepAfterExpiry(payable(address(0)));
        vm.expectRevert(TimeLockMerkleDropH01.InvalidRecipient.selector);
        vm.prank(OWNER);
        drop.sweepAfterExpiry(payable(address(drop)));
        // This test contract has no payable receiver.
        vm.expectRevert(TimeLockMerkleDropH01.SweepFailed.selector);
        vm.prank(OWNER);
        drop.sweepAfterExpiry(payable(address(this)));
        assert(address(drop).balance == 1 ether);
        vm.prank(OWNER);
        drop.sweepAfterExpiry(payable(ALICE));
        assert(address(drop).balance == 0);
    }

    function testOwnerCallbackCannotReenterSweep() public {
        vm.warp(CLOSE);
        _deposit(1 ether);
        vm.etch(OWNER, type(ReenteringOwner).runtimeCode);
        uint256 beforeBalance = OWNER.balance;
        vm.prank(OWNER);
        drop.sweepAfterExpiry(payable(OWNER));
        assert(ReenteringOwner(payable(OWNER)).nestedError() == ReentrancyGuard.ReentrancyGuardReentrantCall.selector);
        assert(OWNER.balance == beforeBalance + 1 ether);
        assert(address(drop).balance == 0);
    }

    function testFuzz_SweepPreservesClaimsAndRecoversLateETH(uint96 initial, uint96 late) public {
        _deposit(initial);
        vm.warp(OPEN);
        vm.prank(ALICE);
        drop.claim(5, ROOT, new bytes32[](0));
        vm.warp(CLOSE);
        uint256 beforeBalance = BOB.balance;
        vm.prank(OWNER);
        drop.sweepAfterExpiry(payable(BOB));
        assert(BOB.balance == beforeBalance + initial);
        vm.warp(CLOSE + 1 days);
        _deposit(late);
        vm.prank(OWNER);
        drop.sweepAfterExpiry(payable(BOB));
        assert(BOB.balance == beforeBalance + initial + late);
        assert(address(drop).balance == 0);
        _assertRecord(5, ALICE, OPEN);
    }

    function _deposit(uint256 amount) private {
        vm.deal(address(this), amount);
        (bool success,) = address(drop).call{value: amount}("");
        assert(success);
    }

    function _assertRecord(uint256 index, address expectedCaller, uint64 expectedTime) private view {
        assert(drop.isClaimed(index));
        (address claimant, bytes32 leaf, uint64 claimedAt) = drop.claimRecord(index);
        assert(claimant == expectedCaller);
        assert(leaf == ROOT);
        assert(claimedAt == expectedTime);
    }

    function _assertUnused(uint256 index) private view {
        assert(!drop.isClaimed(index));
        (address claimant, bytes32 leaf, uint64 claimedAt) = drop.claimRecord(index);
        assert(claimant == address(0) && leaf == bytes32(0) && claimedAt == 0);
    }
}
