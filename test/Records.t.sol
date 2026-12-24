// SPDX-License-Identifier: LGPL-3.0-only
pragma solidity ^0.8.28;

import {LibClone} from "solady/utils/LibClone.sol";
import {Vm} from "forge-std/Vm.sol";
import {Anchoring} from "../src/Anchoring.sol";
import {IAnchoring} from "../src/IAnchoring.sol";
import {AnchoringFixture} from "./support/AnchoringFixture.sol";
import {IPinned, PinnedBuild} from "./support/PinnedBuild.sol";
import {Proofs} from "./support/Proofs.sol";

/// What an indexer and its clients rely on: the events hold every leaf of the tree, and a record
/// takes no storage of its own.
contract RecordsTest is AnchoringFixture, PinnedBuild {
    /// The upgraded contract, with registry 1 holding one record of two versions from before.
    function setUp() public override {
        super.setUp();
        anchoring = Anchoring(LibClone.deployERC1967(_pinned()));
        vm.store(address(anchoring), bytes32(OWNER_SLOT), bytes32(uint256(uint160(owner))));
        _as(alice);
        anchoring.addRegistry("us-ca1", "First Circuit", "{}");
        _add(1, "1 C.C.A. 144");
        _add(1, "1 C.C.A. 144");

        address next = address(new Anchoring());
        _as(owner);
        anchoring.upgradeToAndCall(next, "");
    }

    /// Reads nothing but the logs, each block's time and the peaks.
    function test_the_events_alone_prove_every_record_and_status() public {
        _as(bob);
        anchoring.addRegistry("us-ca9", "Ninth Circuit", "{}");
        _as(alice);
        anchoring.grantRole(1, "1 C.C.A. 144", bob, "editor");

        vm.recordLogs();
        _add(1, "1 C.C.A. 144");
        vm.warp(AT + 1);
        _as(bob);
        anchoring.addRecord(_record(2, "925 F.3d 1339"));
        vm.warp(AT + 2);
        _as(alice);
        anchoring.updateRecordStatus(1, 1, 2, "Superseded"); // a version from before
        vm.warp(AT + 3);
        _as(bob);
        anchoring.addRecord(_record(1, "1 C.C.A. 144")); // by the record's role
        vm.warp(AT + 4);
        _as(alice);
        anchoring.updateRecordStatus(1, 3, 1, "Revoked");
        vm.warp(AT + 5);
        _as(bob);
        anchoring.updateRecordStatus(2, 1, 1, "Revoked"); // the first of its registry

        bytes32[] memory commitments = _commitments(vm.getRecordedLogs());
        (uint64 leafCount, bytes32[] memory peaks, bytes32 root) = anchoring.mmrState();
        assertEq(leafCount, 6);
        assertEq(commitments.length, 6);
        assertEq(root, Proofs.root(commitments));
        for (uint256 leaf = 0; leaf < 6; leaf++) {
            bytes32[] memory siblings = Proofs.prove(commitments, leaf);
            assertTrue(Proofs.verify(commitments[leaf], leaf, siblings, leafCount, peaks));
        }
    }

    /// The leaves the logs describe, as `IAnchoring.mmrState` documents them. The test's calls are
    /// a second apart, so a leaf's place is its time, and a status change's number is its place
    /// among its registry's.
    function _commitments(Vm.Log[] memory logs) private pure returns (bytes32[] memory out) {
        out = new bytes32[](logs.length);
        uint256 n = 0;
        address caller;
        uint64[3] memory changes;
        for (uint256 i = 0; i < logs.length; i++) {
            Vm.Log memory log = logs[i];
            if (log.topics[0] == IAnchoring.AddRecord.selector) {
                caller = address(uint160(uint256(log.topics[1])));
            } else if (log.topics[0] == IAnchoring.RecordData.selector) {
                // The strings are the event's whole data, so it is the content's encoding.
                bytes32 content = keccak256(log.data);
                out[n] = keccak256(abi.encode(bytes32("record"), log.topics[1], log.topics[3], caller, AT + n, content));
                n++;
            } else if (log.topics[0] == IAnchoring.UpdateRecordStatus.selector) {
                caller = address(uint160(uint256(log.topics[1])));
                (uint64 registryId, uint64 recordId, uint64 index, string memory status) =
                    abi.decode(log.data, (uint64, uint64, uint64, string));
                out[n] = keccak256(
                    abi.encode(
                        bytes32("status"),
                        registryId,
                        ++changes[registryId],
                        recordId,
                        index,
                        caller,
                        AT + n,
                        keccak256(bytes(status))
                    )
                );
                n++;
            }
        }
        assembly ("memory-safe") {
            mstore(out, n)
        }
    }

    /// The registry's counts, the leaf count and a peak: what a record or a status change costs.
    function test_a_record_or_a_status_change_writes_three_slots() public {
        _add(1, "a");
        vm.record();
        _add(1, "b");
        (, bytes32[] memory writes) = vm.accesses(address(anchoring));
        assertEq(writes.length, 3);

        vm.record();
        _as(alice);
        anchoring.updateRecordStatus(1, 2, 1, "Revoked");
        (, writes) = vm.accesses(address(anchoring));
        assertEq(writes.length, 3);
    }

    /// Ids go on from the ones in storage, and a status reaches those too.
    function test_a_registry_from_before_goes_on() public {
        _as(alice);
        assertEq(anchoring.addRecord(_record(1, "1 C.C.A. 144")), 2);
        _as(alice);
        vm.expectRevert("record does not exist");
        anchoring.updateRecordStatus(1, 3, 1, "Revoked");

        // Its status changes are counted above the record count an earlier build left.
        _as(alice);
        anchoring.updateRecordStatus(1, 1, 2, "Superseded");
        bytes32 counts = vm.load(address(anchoring), keccak256(abi.encode(uint256(1), uint256(5))));
        assertEq(uint256(counts), 2 | 1 << 64);
    }

    /// A build that serves `records` finds what it wrote, so a node reading its slots does too.
    function test_records_from_before_stay_in_storage() public {
        _add(1, "1 C.C.A. 144");
        _as(alice);
        anchoring.updateRecordStatus(1, 1, 2, "Superseded");

        address pinned = _pinned();
        _as(owner);
        anchoring.upgradeToAndCall(pinned, "");
        (IAnchoring.Record[] memory got,) = IPinned(address(anchoring)).records(1, "1 C.C.A. 144", 0, 0, _page(0, 0));
        assertEq(got[0].index, 2);
        assertEq(got[0].uri, URI);
        assertEq(got[0].status, "Active", "the change is an event alone");
    }

    function _add(uint64 registryId, string memory checksum) private {
        _as(alice);
        anchoring.addRecord(_record(registryId, checksum));
    }
}
