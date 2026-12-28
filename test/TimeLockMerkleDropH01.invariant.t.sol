// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {TimeLockMerkleDropH01} from "../src/TimeLockMerkleDropH01.sol";
import {Test} from "./support/Test.sol";
import {BookkeepingRecipient, RejectingRecipient} from "./support/Recipients.sol";

/// @dev Drives the vault with several callers, colliding indices, good and bad proofs, deposits,
///      forced ETH, sweeps and passing time, and predicts every outcome from its own small model.
///      A wrong prediction is stored in `violation` instead of reverting, because the runner
///      discards reverting calls by default.
contract VaultHandler is Test {
    uint256 public constant OPEN = 1798653600;
    uint256 public constant CLOSE = 1798740000;
    bytes32 public constant ROOT = 0xb63505643141017e44aaae2c90ac6a857adfed5f5f2f0fc8f10414237bb3cf96;
    address public constant OWNER = 0x293a101C65A367263141E0F354f1c6fCD190CEf3;

    struct Entry {
        address claimant;
        uint256 claimedAt;
    }

    TimeLockMerkleDropH01 public immutable drop;
    address payable public immutable accepting;
    address payable public immutable rejecting;

    uint256 public time = OPEN - 2 hours;
    uint256 public deposited;
    uint256 public swept;
    string public violation;

    uint256[] private _indices;
    address[4] private _callers;
    mapping(uint256 index => Entry) public model;

    uint256 public claims;
    uint256 public refusedClaims;
    uint256 public sweeps;
    uint256 public refusedSweeps;

    constructor(TimeLockMerkleDropH01 drop_) {
        drop = drop_;
        accepting = payable(address(new BookkeepingRecipient()));
        rejecting = payable(address(new RejectingRecipient()));
        _callers = [address(0xA11CE), address(0xB0B), address(this), OWNER];
        uint256 top = type(uint256).max;
        _indices = [uint256(0), 1, 255, 256, 257, 511, uint256(1) << 128, top - 255, top - 1, top];
    }

    modifier atModelTime() {
        vm.warp(time);
        _;
    }

    function pass(uint256 step) external {
        // Every fourth step lands on, or one second before, the next edge of the window.
        if (step % 4 == 0 && time < CLOSE) {
            uint256 edge = time < OPEN ? OPEN : CLOSE;
            time = step % 8 == 0 && time < edge - 1 ? edge - 1 : edge;
        } else {
            time += bound(step, 1, 3 hours);
        }
        vm.warp(time);
    }

    function claim(uint256 callerSeed, uint256 indexSeed, uint256 proofKind, bytes32 noise) external atModelTime {
        address caller = _callers[callerSeed % _callers.length];
        uint256 index = _indices[indexSeed % _indices.length];
        bytes32 leaf = ROOT;
        bytes32[] memory proof = new bytes32[](0);
        bool valid = proofKind % 3 != 0;
        if (proofKind % 6 == 0) {
            leaf = noise == ROOT ? ~noise : noise;
        } else if (proofKind % 6 == 3) {
            proof = new bytes32[](1);
            proof[0] = noise;
        }

        bytes memory expected;
        if (time < OPEN) expected = abi.encodeWithSignature("NotYetUnlocked()");
        else if (time >= CLOSE) expected = abi.encodeWithSignature("DropExpired()");
        else if (model[index].claimant != address(0)) expected = abi.encodeWithSignature("AlreadyClaimed()");
        else if (!valid) expected = abi.encodeWithSignature("InvalidProof()");

        vm.prank(caller);
        (bool ok, bytes memory out) = address(drop).call(abi.encodeCall(drop.claim, (index, leaf, proof)));
        if (ok != (expected.length == 0)) _violated("claim allowed or refused wrongly");
        if (keccak256(out) != keccak256(expected)) _violated("claim reverted for the wrong reason");
        if (ok) {
            ++claims;
            model[index] = Entry(caller, time);
        } else {
            ++refusedClaims;
        }
    }

    function deposit(uint96 amount) external atModelTime {
        vm.deal(address(this), amount);
        (bool ok,) = address(drop).call{value: amount}("");
        if (!ok) _violated("deposit refused");
        deposited += amount;
    }

    /// @dev ETH that arrives without `receive` running, as from a block reward.
    function force(uint96 amount) external atModelTime {
        vm.deal(address(drop), address(drop).balance + amount);
        deposited += amount;
    }

    function sweep(uint256 callerSeed, uint256 recipientSeed) external atModelTime {
        // Half the attempts come from the owner.
        address caller = callerSeed % 2 == 0 ? OWNER : _callers[(callerSeed / 2) % 3];
        address payable to = accepting;
        if (recipientSeed % 6 == 1) to = rejecting;
        else if (recipientSeed % 6 == 2) to = payable(address(drop));
        else if (recipientSeed % 6 == 3) to = payable(address(0));

        uint256 held = address(drop).balance;
        uint256 before = accepting.balance;
        bool allowed = caller == OWNER && time >= CLOSE && to != address(0) && to != address(drop)
            && (to != rejecting || held == 0);
        vm.prank(caller);
        (bool ok,) = address(drop).call(abi.encodeCall(drop.sweepAfterExpiry, (to)));
        if (ok != allowed) _violated("sweep allowed or refused wrongly");
        if (address(drop).balance != (ok ? 0 : held)) _violated("sweep left the wrong balance");
        if (accepting.balance - before != (ok ? held : 0)) _violated("sweep paid the wrong amount");
        if (ok) {
            ++sweeps;
            swept += held;
        } else {
            ++refusedSweeps;
        }
    }

    function indices() external view returns (uint256[] memory) {
        return _indices;
    }

    function _violated(string memory what) private {
        if (bytes(violation).length == 0) violation = what;
    }
}

contract TimeLockMerkleDropH01InvariantTest is Test {
    struct FuzzSelector {
        address addr;
        bytes4[] selectors;
    }

    TimeLockMerkleDropH01 private drop;
    VaultHandler private handler;

    function setUp() public {
        drop = new TimeLockMerkleDropH01();
        handler = new VaultHandler(drop);
        vm.warp(handler.time());
    }

    /// @dev Read by forge's invariant runner.
    function targetContracts() public view returns (address[] memory targets) {
        targets = new address[](1);
        targets[0] = address(handler);
    }

    /// @dev Read by forge's invariant runner.
    function targetSelectors() public view returns (FuzzSelector[] memory targets) {
        bytes4[] memory selectors = new bytes4[](5);
        selectors[0] = VaultHandler.pass.selector;
        selectors[1] = VaultHandler.claim.selector;
        selectors[2] = VaultHandler.deposit.selector;
        selectors[3] = VaultHandler.force.selector;
        selectors[4] = VaultHandler.sweep.selector;
        targets = new FuzzSelector[](1);
        targets[0] = FuzzSelector(address(handler), selectors);
    }

    /// @dev Every claim and sweep did exactly what the model predicted, with the brief's error.
    /// forge-config: default.invariant.runs = 256
    /// forge-config: default.invariant.depth = 64
    function invariant_EveryCallBehavesAsTheModelPredicts() public view {
        assertEq(handler.violation(), "", "the vault departed from the model");
    }

    /// @dev Conservation: the vault holds what arrived less what the owner swept.
    /// forge-config: default.invariant.runs = 256
    /// forge-config: default.invariant.depth = 64
    function invariant_BalanceIsDepositsLessSweeps() public view {
        assertEq(address(drop).balance, handler.deposited() - handler.swept(), "vault balance");
        assertEq(handler.accepting().balance, handler.swept(), "swept ETH went elsewhere");
        assertEq(handler.rejecting().balance, 0, "a rejecting recipient was paid");
        if (handler.time() < handler.CLOSE()) assertEq(handler.swept(), 0, "ETH left before expiry");
    }

    /// @dev A record is written once, by the first claimant, and never changes; unused stays empty.
    /// forge-config: default.invariant.runs = 256
    /// forge-config: default.invariant.depth = 64
    function invariant_RecordsAreTheFirstClaims() public view {
        uint256[] memory indices = handler.indices();
        uint256 claimed;
        for (uint256 i; i < indices.length; ++i) {
            (address expected, uint256 at) = handler.model(indices[i]);
            (address claimant, bytes32 leaf, uint64 claimedAt) = drop.claimRecord(indices[i]);
            bool used = expected != address(0);
            if (used) ++claimed;
            assertTrue(drop.isClaimed(indices[i]) == used, "bitmap");
            assertEq(claimant, expected, "claimant");
            assertEq(claimedAt, at, "claimedAt");
            assertEq(leaf, used ? handler.ROOT() : bytes32(0), "leaf");
            assertTrue(!used || (at >= handler.OPEN() && at < handler.CLOSE()), "claimed outside the window");
        }
        assertEq(claimed, handler.claims(), "one successful claim per index");
    }

    /// forge-config: default.invariant.runs = 256
    /// forge-config: default.invariant.depth = 64
    function invariant_ConfigurationNeverChanges() public {
        uint256 time = handler.time();
        vm.warp(time);
        assertTrue(drop.isWindowOpen() == (time >= handler.OPEN() && time < handler.CLOSE()), "window");
        assertEq(drop.totalSupply(), 0, "totalSupply");
        assertEq(drop.owner(), handler.OWNER(), "owner");
        assertEq(drop.MERKLE_ROOT(), handler.ROOT(), "root");
        assertEq(drop.UNLOCK_AT(), handler.OPEN(), "unlock");
        assertEq(drop.EXPIRES_AT(), handler.CLOSE(), "expiry");
    }

    /// @dev Whatever happened before, the owner can still take everything out after expiry.
    function afterInvariant() public {
        if (handler.time() < handler.CLOSE()) vm.warp(handler.CLOSE());
        else vm.warp(handler.time());
        address owner = handler.OWNER();
        address payable to = handler.accepting();
        vm.prank(owner);
        drop.sweepAfterExpiry(to);
        assertEq(address(drop).balance, 0, "ETH is stuck");
        assertEq(to.balance, handler.deposited(), "not all ETH was recovered");
    }

    /// @dev The invariants say nothing if the handler never gets anywhere: one fixed sequence that
    ///      must reach every kind of outcome.
    function test_HandlerReachesEveryOutcome() public {
        handler.claim(0, 0, 1, 0); // too early
        assertEq(handler.refusedClaims(), 1, "early claim");
        handler.pass(4); // to the opening second
        assertEq(handler.time(), handler.OPEN(), "opening");
        handler.claim(0, 0, 0, 0); // wrong leaf
        handler.claim(0, 0, 3, 0); // extra sibling
        handler.claim(0, 0, 1, 0); // first claim
        handler.claim(1, 0, 1, 0); // duplicate
        assertEq(handler.claims(), 1, "claim");
        assertEq(handler.refusedClaims(), 4, "refused claims");
        handler.deposit(5);
        handler.force(6);
        handler.pass(8); // to the last second
        assertEq(handler.time(), handler.CLOSE() - 1, "last second");
        handler.claim(1, 1, 1, 0);
        handler.sweep(0, 0); // owner, one second early
        handler.pass(4); // to expiry
        handler.claim(1, 2, 1, 0); // too late
        assertEq(handler.claims(), 2, "last-second claim");
        assertEq(handler.refusedClaims(), 5, "late claim");
        handler.sweep(1, 0); // stranger
        handler.sweep(0, 1); // rejecting recipient
        handler.sweep(0, 2); // the vault itself
        handler.sweep(0, 3); // the zero address
        assertEq(handler.refusedSweeps(), 5, "refused sweeps");
        handler.sweep(0, 0);
        assertEq(handler.sweeps(), 1, "sweep");
        assertEq(handler.swept(), 11, "swept");
        invariant_EveryCallBehavesAsTheModelPredicts();
        invariant_BalanceIsDepositsLessSweeps();
        invariant_RecordsAreTheFirstClaims();
        invariant_ConfigurationNeverChanges();
    }
}
