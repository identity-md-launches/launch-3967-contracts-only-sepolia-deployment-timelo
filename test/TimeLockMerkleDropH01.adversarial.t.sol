// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {TimeLockMerkleDropH01} from "../src/TimeLockMerkleDropH01.sol";
import {Vm} from "./support/Test.sol";
import {WalletGas} from "./support/WalletGas.sol";
import {
    BookkeepingRecipient,
    BouncingRecipient,
    GasBurningRecipient,
    RejectingRecipient
} from "./support/Recipients.sol";

/// @notice Inputs the implementation may not have considered: edges of time, index and proof, the
///         exact external interface of the brief, hostile sweep recipients and a wallet's gas.
/// @dev Expected values are written out from the brief, never read back from the contract.
contract TimeLockMerkleDropH01AdversarialTest is WalletGas {
    uint256 private constant OPEN = 1798653600;
    uint256 private constant CLOSE = 1798740000;
    bytes32 private constant ROOT = 0xb63505643141017e44aaae2c90ac6a857adfed5f5f2f0fc8f10414237bb3cf96;
    address private constant OWNER = 0x293a101C65A367263141E0F354f1c6fCD190CEf3;
    address private constant ALICE = address(0xA11CE);
    address private constant BOB = address(0xB0B);

    bytes4 private constant NOT_YET_UNLOCKED = bytes4(keccak256("NotYetUnlocked()"));
    bytes4 private constant DROP_EXPIRED = bytes4(keccak256("DropExpired()"));
    bytes4 private constant ALREADY_CLAIMED = bytes4(keccak256("AlreadyClaimed()"));
    bytes4 private constant INVALID_PROOF = bytes4(keccak256("InvalidProof()"));

    TimeLockMerkleDropH01 private drop;
    bytes32[] private none;

    function setUp() public {
        vm.warp(OPEN - 1 days);
        drop = new TimeLockMerkleDropH01();
    }

    // ------------------------------------------------------------------ deployment and interface

    function test_ConstructorSucceedsAtEveryEdgeOfTime() public {
        uint256[8] memory times = [0, 1, OPEN - 1, OPEN, CLOSE - 1, CLOSE, type(uint64).max, type(uint256).max];
        for (uint256 i; i < times.length; ++i) {
            vm.warp(times[i]);
            TimeLockMerkleDropH01 late = new TimeLockMerkleDropH01();
            assertEq(late.EXPIRES_AT(), CLOSE, "deployment time moved the deadline");
            assertEq(late.isWindowOpen(), times[i] == OPEN || times[i] == CLOSE - 1, "window depends on deployment");
        }
    }

    function test_ConstructorRefusesETH() public {
        bytes memory code = type(TimeLockMerkleDropH01).creationCode;
        vm.deal(address(this), 1);
        address created;
        assembly ("memory-safe") {
            created := create(1, add(code, 32), mload(code))
        }
        assertEq(created, address(0), "constructor accepted ETH");
    }

    /// @dev Raw calldata with the brief's signatures, so a renamed or retyped function fails here.
    function test_InterfaceOfTheBrief() public {
        assertEq(_view("DROP_HOUR()"), abi.encode(uint8(1)), "DROP_HOUR");
        assertEq(_view("UNLOCK_AT()"), abi.encode(OPEN), "UNLOCK_AT");
        assertEq(_view("EXPIRES_AT()"), abi.encode(CLOSE), "EXPIRES_AT");
        assertEq(_view("MERKLE_ROOT()"), abi.encode(ROOT), "MERKLE_ROOT");
        assertEq(_view("symbol()"), abi.encode("TLMD01"), "symbol");
        assertEq(_view("totalSupply()"), abi.encode(uint256(0)), "totalSupply");
        assertEq(_view("isWindowOpen()"), abi.encode(false), "isWindowOpen");

        vm.warp(OPEN + 5);
        vm.recordLogs();
        vm.prank(ALICE);
        (bool ok, bytes memory out) =
            address(drop).call(abi.encodeWithSignature("claim(uint256,bytes32,bytes32[])", uint256(300), ROOT, none));
        assertTrue(ok, "claim");
        assertEq(out.length, 0, "claim returns nothing");

        Vm.Log[] memory logs = vm.getRecordedLogs();
        assertEq(logs.length, 1, "a claim emits one event");
        assertEq(logs[0].emitter, address(drop), "emitter");
        assertEq(logs[0].topics.length, 4, "hour, index and claimant are indexed");
        assertEq(logs[0].topics[0], keccak256("DropClaimed(uint8,uint256,address,bytes32,uint64)"), "topic0");
        assertEq(uint256(logs[0].topics[1]), 1, "dropHour");
        assertEq(uint256(logs[0].topics[2]), 300, "index");
        assertEq(uint256(logs[0].topics[3]), uint256(uint160(ALICE)), "claimant");
        assertEq(logs[0].data, abi.encode(ROOT, OPEN + 5), "leaf and claimedAt");

        (ok, out) = address(drop).staticcall(abi.encodeWithSignature("claimRecord(uint256)", uint256(300)));
        assertTrue(ok, "claimRecord");
        assertEq(out, abi.encode(ALICE, ROOT, OPEN + 5), "claimRecord order");
        (ok, out) = address(drop).staticcall(abi.encodeWithSignature("isClaimed(uint256)", uint256(300)));
        assertTrue(ok && abi.decode(out, (bool)), "isClaimed");
        (ok, out) = address(drop).staticcall(abi.encodeWithSignature("verifyLeaf(bytes32,bytes32[])", ROOT, none));
        assertTrue(ok && abi.decode(out, (bool)), "verifyLeaf");
    }

    /// @dev The brief excludes pausing, upgrading, minting and any other admin control. Even the owner
    ///      gets a revert, before, during and after the window.
    function test_NoOtherAdminOrTokenFunctionExists() public {
        string[14] memory absent = [
            "pause()",
            "unpause()",
            "initialize()",
            "upgradeTo(address)",
            "upgradeToAndCall(address,bytes)",
            "transferOwnership(address)",
            "renounceOwnership()",
            "mint(address,uint256)",
            "transfer(address,uint256)",
            "approve(address,uint256)",
            "withdraw()",
            "setMerkleRoot(bytes32)",
            "setExpiresAt(uint64)",
            "sweep(address)"
        ];
        uint256[3] memory times = [OPEN - 1, OPEN, CLOSE];
        for (uint256 t; t < times.length; ++t) {
            vm.warp(times[t]);
            for (uint256 i; i < absent.length; ++i) {
                vm.prank(OWNER);
                (bool ok,) = address(drop).call(abi.encodeWithSignature(absent[i], uint256(1), uint256(64), uint256(0)));
                assertFalse(ok, absent[i]);
            }
        }
    }

    // ------------------------------------------------------------------------------------- time

    function test_TimeErrorsAtTheExtremes() public {
        uint256[3] memory early = [uint256(0), 1, OPEN - 1];
        for (uint256 i; i < early.length; ++i) {
            vm.warp(early[i]);
            vm.expectRevert(NOT_YET_UNLOCKED);
            drop.claim(0, ROOT, none);
        }
        // Past uint64 the stored timestamp would wrap back to an in-window value.
        uint256[5] memory late = [CLOSE, CLOSE + 1, type(uint64).max, (uint256(1) << 64) + OPEN, type(uint256).max];
        for (uint256 i; i < late.length; ++i) {
            vm.warp(late[i]);
            assertFalse(drop.isWindowOpen(), "open after expiry");
            vm.expectRevert(DROP_EXPIRED);
            drop.claim(0, ROOT, none);
        }
        _assertUnused(0);
    }

    /// forge-config: default.fuzz.runs = 1000
    function testFuzz_ClaimSucceedsExactlyWhileTheWindowIsOpen(uint256 time, uint256 index) public {
        // Half the runs land within two days of the window, where the edges are.
        if (time % 2 == 0) time = OPEN - 1 days + time % 3 days;
        vm.warp(time);
        bool open = time >= OPEN && time < CLOSE;
        assertEq(drop.isWindowOpen(), open, "isWindowOpen");
        if (time < OPEN) vm.expectRevert(NOT_YET_UNLOCKED);
        else if (time >= CLOSE) vm.expectRevert(DROP_EXPIRED);
        vm.prank(ALICE);
        drop.claim(index, ROOT, none);
        assertEq(drop.isClaimed(index), open, "claimed only while open");
    }

    // ------------------------------------------------------------------------------ claims

    function test_ClaimRefusesETH() public {
        vm.warp(OPEN);
        vm.deal(ALICE, 1);
        vm.prank(ALICE);
        (bool ok,) = address(drop).call{value: 1}(abi.encodeCall(drop.claim, (0, ROOT, none)));
        assertFalse(ok, "claim took ETH");
        _assertUnused(0);
    }

    function test_ClaimRefusesTruncatedCalldata() public {
        vm.warp(OPEN);
        bytes32[] memory one = new bytes32[](1);
        bytes memory data = abi.encodeCall(drop.claim, (0, ROOT, one));
        assembly ("memory-safe") {
            mstore(data, sub(mload(data), 1))
        }
        (bool ok,) = address(drop).call(data);
        assertFalse(ok, "read a proof past the calldata");
        _assertUnused(0);
    }

    /// @dev A whole word of indices, claimed one by one, must neither collide nor spill over.
    function test_EveryBitOfABitmapWordIsIndependent() public {
        vm.warp(OPEN);
        for (uint256 i = 256; i < 512; ++i) {
            assertFalse(drop.isClaimed(i), "claimed early");
            drop.claim(i, ROOT, none);
            assertTrue(drop.isClaimed(i), "not claimed");
        }
        for (uint256 i = 256; i < 512; ++i) {
            vm.expectRevert(ALREADY_CLAIMED);
            drop.claim(i, ROOT, none);
        }
        _assertUnused(255);
        _assertUnused(512);
    }

    /// @dev "Packed": neighbours share a written slot holding one bit each, other words do not.
    ///      Found from the slots a claim writes, so it does not depend on the storage layout.
    function test_ClaimsArePackedIntoOneBitEach() public {
        vm.warp(OPEN);
        bytes32[] memory first = _slotsWrittenBy(0);
        bytes32[] memory neighbour = _slotsWrittenBy(1);
        bytes32[] memory last = _slotsWrittenBy(255);
        bytes32[] memory nextWord = _slotsWrittenBy(256);

        (uint256 shared, bytes32 word) = _shared(first, neighbour);
        assertEq(shared, 1, "neighbours share one slot");
        assertEq(uint256(vm.load(address(drop), word)), (uint256(1) << 255) | 3, "one bit per index");
        (shared,) = _shared(first, last);
        assertEq(shared, 1, "0 and 255 share one slot");
        (shared,) = _shared(first, nextWord);
        assertEq(shared, 0, "0 and 256 share nothing");
    }

    /// forge-config: default.fuzz.runs = 1000
    function testFuzz_ArbitraryProofsAreRefusedAndLeaveNothingBehind(
        uint256 index,
        bytes32 leaf,
        bytes32[] calldata proof
    ) public {
        // The one input known to verify without the organiser's tree; it is covered elsewhere.
        if (leaf == ROOT && proof.length == 0) leaf = ~leaf;
        assertFalse(drop.verifyLeaf(leaf, proof), "a random proof verified");
        vm.warp(OPEN);
        vm.expectRevert(INVALID_PROOF);
        drop.claim(index, leaf, proof);
        _assertUnused(index);
        // The refusal does not burn the index.
        vm.prank(BOB);
        drop.claim(index, ROOT, none);
        assertTrue(drop.isClaimed(index), "refused index was burned");
    }

    function test_VeryLongProofIsRefusedNotAccepted() public {
        vm.warp(OPEN);
        bytes32[] memory proof = new bytes32[](1000);
        vm.expectRevert(INVALID_PROOF);
        drop.claim(0, ROOT, proof);
        _assertUnused(0);
    }

    // ----------------------------------------------------------- nonempty proofs on a known tree

    /// @dev The organiser's leaves are not published, so no nonempty proof for the real root can be
    ///      written here. The compiled contract with only its root replaced runs the same code on a
    ///      tree this test builds itself.
    /// forge-config: default.fuzz.runs = 500
    function testFuzz_MembershipOnAKnownTree(uint256 seed, uint256 size, uint256 pick, uint256 index) public {
        size = bound(size, 2, 40);
        pick = bound(pick, 0, size - 1);
        bytes32[] memory leaves = new bytes32[](size);
        for (uint256 i; i < size; ++i) {
            leaves[i] = keccak256(abi.encode(seed, i));
        }
        (bytes32 root, bytes32[] memory proof) = _tree(leaves, pick);
        TimeLockMerkleDropH01 known = _withRoot(root);
        assertEq(known.MERKLE_ROOT(), root, "root replaced");

        assertTrue(known.verifyLeaf(leaves[pick], proof), "a member was refused");
        assertFalse(drop.verifyLeaf(leaves[pick], proof), "the real root accepted another tree");

        vm.warp(OPEN - 1);
        vm.expectRevert(NOT_YET_UNLOCKED);
        known.claim(index, leaves[pick], proof);

        vm.warp(OPEN);
        bytes32 outsider = keccak256(abi.encode(seed, size));
        vm.expectRevert(INVALID_PROOF);
        known.claim(index, outsider, proof);

        vm.expectRevert(INVALID_PROOF);
        known.claim(index, leaves[pick], none);

        // Any single flipped bit in any sibling breaks the proof.
        uint256 at = seed % proof.length;
        bytes32 good = proof[at];
        proof[at] = good ^ bytes32(uint256(1) << (seed >> 248));
        vm.expectRevert(INVALID_PROOF);
        known.claim(index, leaves[pick], proof);
        proof[at] = good;

        assertFalse(known.isClaimed(index), "a refused proof claimed");
        vm.warp(CLOSE - 1);
        vm.prank(ALICE);
        known.claim(index, leaves[pick], proof);
        (address claimant, bytes32 leaf, uint64 claimedAt) = known.claimRecord(index);
        assertEq(claimant, ALICE, "claimant");
        assertEq(leaf, leaves[pick], "the submitted leaf is stored, not the root");
        assertEq(claimedAt, CLOSE - 1, "claimedAt");
        vm.expectRevert(ALREADY_CLAIMED);
        known.claim(index, leaves[pick], proof);
    }

    // ------------------------------------------------------------------------------------ sweep

    /// forge-config: default.fuzz.runs = 1000
    function testFuzz_OnlyTheOwnerSweepsAndOnlyFromExpiry(address caller, uint256 time, uint96 amount) public {
        if (time % 4 == 0) caller = OWNER;
        if (time % 2 == 0) time = OPEN - 1 days + time % 3 days;
        address payable to = payable(address(new BookkeepingRecipient()));
        vm.deal(address(drop), amount);
        vm.warp(time);
        bool allowed = caller == OWNER && time >= CLOSE;
        vm.prank(caller);
        (bool ok,) = address(drop).call(abi.encodeCall(drop.sweepAfterExpiry, (to)));
        assertEq(ok, allowed, "sweep gate");
        assertEq(to.balance, allowed ? amount : 0, "recipient");
        assertEq(address(drop).balance, allowed ? 0 : amount, "vault");
    }

    function test_SweepRevertsForStrangersEvenWithNothingToSweep() public {
        vm.warp(CLOSE);
        vm.expectRevert(TimeLockMerkleDropH01.NotOwner.selector);
        vm.prank(ALICE);
        drop.sweepAfterExpiry(payable(ALICE));
        vm.warp(CLOSE - 1);
        vm.expectRevert(TimeLockMerkleDropH01.DropNotExpired.selector);
        vm.prank(OWNER);
        drop.sweepAfterExpiry(payable(ALICE));
    }

    function test_SweepRefusesETH() public {
        vm.warp(CLOSE);
        vm.deal(OWNER, 1);
        vm.prank(OWNER);
        (bool ok,) = address(drop).call{value: 1}(abi.encodeCall(drop.sweepAfterExpiry, (payable(BOB))));
        assertFalse(ok, "sweep took ETH");
    }

    function test_HostileRecipientsCannotLoseOrLockETH() public {
        vm.deal(address(drop), 3 ether);
        vm.warp(CLOSE);

        address payable rejecting = payable(address(new RejectingRecipient()));
        vm.expectRevert(TimeLockMerkleDropH01.SweepFailed.selector);
        vm.prank(OWNER);
        drop.sweepAfterExpiry(rejecting);
        assertEq(address(drop).balance, 3 ether, "after a refusal");

        address payable burning = payable(address(new GasBurningRecipient()));
        vm.expectRevert(TimeLockMerkleDropH01.SweepFailed.selector);
        vm.prank(OWNER);
        drop.sweepAfterExpiry{gas: 2_000_000}(burning);
        assertEq(address(drop).balance, 3 ether, "after a gas burner");

        // ETH deposited while the sweep runs stays, and the guard lets the next sweep through.
        address payable bouncing = payable(address(new BouncingRecipient()));
        vm.prank(OWNER);
        drop.sweepAfterExpiry(bouncing);
        assertEq(bouncing.balance, 1.5 ether, "kept by the recipient");
        assertEq(address(drop).balance, 1.5 ether, "sent back");
        vm.prank(OWNER);
        drop.sweepAfterExpiry(payable(BOB));
        assertEq(BOB.balance, 1.5 ether, "second sweep");
        assertEq(address(drop).balance, 0, "empty");
    }

    function test_DepositsArriveFromATwoThousandThreeHundredGasTransferButNotWithData() public {
        vm.deal(address(this), 2);
        payable(address(drop)).transfer(1);
        assertEq(address(drop).balance, 1, "transfer");
        (bool ok,) = address(drop).call{value: 1}(hex"deadbeef");
        assertFalse(ok, "an unknown function accepted ETH");
        assertEq(address(drop).balance, 1, "unchanged");
    }

    // -------------------------------------------------------------------------- a wallet's gas

    /// @dev The sweep catches a failed call, so it must not succeed short of gas with nothing sent.
    function test_SweepDoesTheSameAtAWalletsGas() public {
        address payable contractRecipient = payable(address(new BookkeepingRecipient()));
        vm.warp(CLOSE);
        assertSameAtWalletGas(OWNER, address(drop), abi.encodeCall(drop.sweepAfterExpiry, (payable(BOB))));
        vm.deal(address(drop), 1 ether);
        assertSameAtWalletGas(OWNER, address(drop), abi.encodeCall(drop.sweepAfterExpiry, (payable(BOB))));
        assertSameAtWalletGas(OWNER, address(drop), abi.encodeCall(drop.sweepAfterExpiry, (contractRecipient)));
    }

    function test_ClaimAndDepositDoTheSameAtAWalletsGas() public {
        vm.warp(OPEN);
        assertSameAtWalletGas(ALICE, address(drop), abi.encodeCall(drop.claim, (7, ROOT, none)));
        vm.deal(ALICE, 1 ether);
        assertSameAtWalletGas(ALICE, address(drop), 1 ether, "");
    }

    /// @dev Whatever gas the owner sends, a sweep that returns has paid.
    /// forge-config: default.fuzz.runs = 1000
    function testFuzz_ASweepThatReturnsHasPaid(uint256 gasLimit) public {
        gasLimit = bound(gasLimit, 0, 200_000);
        BookkeepingRecipient to = new BookkeepingRecipient();
        vm.deal(address(drop), 1 ether);
        vm.warp(CLOSE);
        vm.prank(OWNER);
        (bool ok,) = address(drop).call{gas: gasLimit}(abi.encodeCall(drop.sweepAfterExpiry, (payable(address(to)))));
        assertEq(to.receipts(), ok ? 1 : 0, "paid exactly when it returned");
        assertEq(address(drop).balance, ok ? 0 : 1 ether, "vault balance");
    }

    // ---------------------------------------------------------------------------------- helpers

    function assertEq(bool left, bool right, string memory reason) private pure {
        assertTrue(left == right, reason);
    }

    function _view(string memory signature) private view returns (bytes memory out) {
        bool ok;
        (ok, out) = address(drop).staticcall(abi.encodeWithSignature(signature));
        assertTrue(ok, signature);
    }

    function _assertUnused(uint256 index) private view {
        assertFalse(drop.isClaimed(index), "index is claimed");
        (address claimant, bytes32 leaf, uint64 claimedAt) = drop.claimRecord(index);
        assertTrue(claimant == address(0) && leaf == 0 && claimedAt == 0, "unused index has a record");
    }

    function _slotsWrittenBy(uint256 index) private returns (bytes32[] memory writes) {
        vm.record();
        drop.claim(index, ROOT, none);
        (, writes) = vm.accesses(address(drop));
    }

    function _shared(bytes32[] memory a, bytes32[] memory b) private pure returns (uint256 count, bytes32 slot) {
        for (uint256 i; i < a.length; ++i) {
            for (uint256 j; j < b.length; ++j) {
                if (a[i] == b[j]) {
                    ++count;
                    slot = a[i];
                }
            }
        }
    }

    /// @dev Sorted-pair keccak tree; an odd node moves up unhashed.
    function _tree(bytes32[] memory level, uint256 at) private pure returns (bytes32 root, bytes32[] memory proof) {
        bytes32[] memory siblings = new bytes32[](16);
        uint256 depth;
        while (level.length > 1) {
            if ((at ^ 1) < level.length) siblings[depth++] = level[at ^ 1];
            bytes32[] memory above = new bytes32[]((level.length + 1) / 2);
            for (uint256 i; i < above.length; ++i) {
                if (2 * i + 1 == level.length) {
                    above[i] = level[2 * i];
                } else {
                    (bytes32 a, bytes32 b) = (level[2 * i], level[2 * i + 1]);
                    above[i] = a < b ? keccak256(bytes.concat(a, b)) : keccak256(bytes.concat(b, a));
                }
            }
            level = above;
            at /= 2;
        }
        proof = new bytes32[](depth);
        for (uint256 i; i < depth; ++i) {
            proof[i] = siblings[i];
        }
        root = level[0];
    }

    function _withRoot(bytes32 root) private returns (TimeLockMerkleDropH01 known) {
        bytes memory code = address(drop).code;
        uint256 replaced;
        for (uint256 i = 32; i <= code.length; ++i) {
            bytes32 word;
            assembly ("memory-safe") {
                word := mload(add(code, i))
            }
            if (word != ROOT) continue;
            assembly ("memory-safe") {
                mstore(add(code, i), root)
            }
            ++replaced;
        }
        assertTrue(replaced != 0, "root not found in the bytecode");
        known = TimeLockMerkleDropH01(payable(address(0x70071)));
        vm.etch(address(known), code);
    }
}
