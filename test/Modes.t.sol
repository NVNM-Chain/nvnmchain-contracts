// SPDX-License-Identifier: LGPL-3.0-only
pragma solidity ^0.8.28;

import {LibClone} from "solady/utils/LibClone.sol";
import {Vm} from "forge-std/Vm.sol";
import {Anchoring} from "../src/Anchoring.sol";
import {IAnchoring} from "../src/IAnchoring.sol";
import {AnchoringFixture} from "./support/AnchoringFixture.sol";
import {PinnedBuild} from "./support/PinnedBuild.sol";
import {Proofs} from "./support/Proofs.sol";

/// A registry in each `IAnchoring.Mode`, side by side on a contract upgraded from the pinned build.
contract ModesTest is AnchoringFixture, PinnedBuild {
    uint64 internal constant STORED = 1;
    uint64 internal constant COMPACT = 2;
    uint64 internal constant EVENTS = 3;

    string internal constant CHECKSUM = "1 C.C.A. 144";
    string internal constant OTHER = "925 F.3d 1339";

    /// Three registries of alice's, each holding `CHECKSUM` in two versions from before the
    /// upgrade; two of them then leave `Mode.Stored`.
    function setUp() public override {
        super.setUp();
        anchoring = Anchoring(LibClone.deployERC1967(_pinned()));
        vm.store(address(anchoring), bytes32(OWNER_SLOT), bytes32(uint256(uint160(owner))));
        for (uint64 id = 1; id <= 3; id++) {
            _as(alice);
            anchoring.addRegistry("us-ca1", "First Circuit", "{}");
            _add(id, CHECKSUM);
            _add(id, CHECKSUM);
        }

        address next = address(new Anchoring());
        _as(owner);
        anchoring.upgradeToAndCall(next, "");
        _as(alice);
        anchoring.setMode(COMPACT, IAnchoring.Mode.Compact);
        _as(alice);
        anchoring.setMode(EVENTS, IAnchoring.Mode.Events);
    }

    /// The upgrade alone changes nothing for a registry: a new version, a stored status, no leaf.
    function test_a_registry_stores_its_records_until_its_admin_moves_it() public {
        assertEq(uint8(anchoring.registryMode(STORED)), uint8(IAnchoring.Mode.Stored));

        vm.recordLogs();
        _as(alice);
        assertEq(anchoring.addRecord(_record(STORED, CHECKSUM)), 1, "a version, not a record");
        _as(alice);
        anchoring.updateRecordStatus(STORED, 1, 3, "Revoked");
        Vm.Log[] memory logs = vm.getRecordedLogs();
        assertEq(logs.length, 2);
        assertEq(logs[0].topics[0], IAnchoring.AddRecord.selector);
        assertEq(logs[1].topics[0], IAnchoring.UpdateRecordStatus.selector);

        (IAnchoring.Record[] memory got,) = anchoring.records(STORED, CHECKSUM, 0, 0, _page(0, 0));
        assertEq(got[0].index, 3);
        assertEq(got[0].status, "Revoked");
        (uint64 leafCount,,) = anchoring.mmrState();
        assertEq(leafCount, 0);
    }

    function test_only_its_admin_moves_a_registry_and_only_to_keep_less() public {
        _as(alice);
        anchoring.grantRole(STORED, "", bob, "editor");
        for (uint64 id = 1; id <= 4; id++) {
            _as(bob);
            vm.expectRevert("unauthorized");
            anchoring.setMode(id, IAnchoring.Mode.Events);
        }

        IAnchoring.Mode[3] memory modes = [IAnchoring.Mode.Stored, IAnchoring.Mode.Compact, IAnchoring.Mode.Events];
        for (uint64 id = 1; id <= 3; id++) {
            // Each registry is in the mode its id is one above.
            for (uint256 mode = 0; mode < id; mode++) {
                _as(alice);
                vm.expectRevert("a registry only moves to a mode that keeps less");
                anchoring.setMode(id, modes[mode]);
            }
        }

        vm.expectEmit(address(anchoring));
        emit IAnchoring.SetMode(alice, COMPACT, IAnchoring.Mode.Events);
        _as(alice);
        anchoring.setMode(COMPACT, IAnchoring.Mode.Events);
        assertEq(uint8(anchoring.registryMode(COMPACT)), uint8(IAnchoring.Mode.Events));
    }

    /// By id it reverts; the pages over every registry pass it, though it stored the checksum.
    function test_records_reads_only_the_registries_that_store() public {
        for (uint64 id = COMPACT; id <= EVENTS; id++) {
            vm.expectRevert("registry keeps its records in events");
            anchoring.records(id, "", 0, 0, _page(0, 0));
            vm.expectRevert("registry keeps its records in events");
            anchoring.records(id, CHECKSUM, 0, 0, _page(0, 0));
            vm.expectRevert("registry keeps its records in events");
            anchoring.records(id, "", 1, 2, _page(0, 0));
        }

        (IAnchoring.Record[] memory held,) = anchoring.records(0, CHECKSUM, 0, 0, _page(0, 0));
        assertEq(held.length, 1);
        assertEq(held[0].registryId, STORED);
        (IAnchoring.Record[] memory all, IAnchoring.PageResponse memory page) =
            anchoring.records(0, "", 0, 0, _page(0, 0));
        assertEq(all.length, 1);
        assertEq(all[0].registryId, STORED);
        assertEq(page.nextKey.length, 0);

        (IAnchoring.Registry[] memory registries,) = anchoring.registries(0, _page(0, 0));
        assertEq(registries.length, 3);
    }

    /// Whatever its registry keeps, and none of them if one is refused.
    function test_add_records_anchors_each_as_add_record_would() public {
        IAnchoring.Record[] memory records = new IAnchoring.Record[](3);
        records[0] = _record(STORED, OTHER);
        records[1] = _record(EVENTS, OTHER);
        records[2] = _record(COMPACT, OTHER);

        vm.recordLogs();
        _as(alice);
        anchoring.addRecords(records);
        assertEq(vm.getRecordedLogs().length, 5, "AddRecord for each, RecordData for the two not stored");
        (uint64 leafCount,,) = anchoring.mmrState();
        assertEq(leafCount, 2);
        (IAnchoring.Record[] memory got,) = anchoring.records(STORED, OTHER, 0, 0, _page(0, 0));
        assertEq(got[0].recordId, 2);
        (uint64 latest,,) = anchoring.latest(COMPACT, OTHER);
        assertEq(latest, 2);

        _as(bob);
        vm.expectRevert("unauthorized");
        anchoring.addRecords(records);
        records[2] = _record(COMPACT, "");
        _as(alice);
        vm.expectRevert("checksum cannot be empty");
        anchoring.addRecords(records);
        (leafCount,,) = anchoring.mmrState();
        assertEq(leafCount, 2, "the two before the refused one are undone");
    }

    /// A walk of every record, one a page, that a registry leaves part-way.
    function test_a_cursor_in_a_registry_that_left_stored_starts_the_next() public {
        for (uint64 id = 4; id <= 5; id++) {
            _as(alice);
            anchoring.addRegistry("us-ca9", "Ninth Circuit", "{}");
            _add(id, "a");
            _add(id, "b");
        }
        IAnchoring.PageRequest memory page = _page(0, 1);
        IAnchoring.Record[] memory got;
        IAnchoring.PageResponse memory next;
        for (uint64 registryId = 1; registryId <= 4; registryId += 3) {
            (got, next) = anchoring.records(0, "", 0, 0, page);
            assertEq(got[0].registryId, registryId);
            assertEq(got[0].recordId, 1);
            page.key = next.nextKey;
        }

        _as(alice);
        anchoring.setMode(4, IAnchoring.Mode.Events);
        (got,) = anchoring.records(0, "", 0, 0, page);
        assertEq(got[0].registryId, 5);
        assertEq(got[0].checksum, "a", "the first record of the next registry");
    }

    /// An offset that outlasts one page's scan goes on from the cursor, whatever its registry keeps.
    function test_the_rest_of_an_offset_goes_on_past_a_registry_that_left_stored() public {
        for (uint64 id = 4; id <= 202; id++) {
            _as(alice);
            anchoring.addRegistry("us-ca9", "Ninth Circuit", "{}");
        }
        _as(alice);
        anchoring.setMode(201, IAnchoring.Mode.Events);
        _add(202, "a");
        _add(202, "b");

        // The offset passes registry 1's record and (202, a). The first page reads up to registry 200.
        (IAnchoring.Record[] memory got, IAnchoring.PageResponse memory next) =
            anchoring.records(0, "", 0, 0, _page(2, 1));
        assertEq(got.length, 0);
        IAnchoring.PageRequest memory page = _page(0, 1);
        page.key = next.nextKey;
        (got,) = anchoring.records(0, "", 0, 0, page);
        assertEq(got[0].checksum, "b");

        // An offset with the mark's bit is past every record, on the next page too.
        (got, next) = anchoring.records(0, "", 0, 0, _page((1 << 63) + 1, 1));
        assertEq(got.length, 0);
        page.key = next.nextKey;
        (got,) = anchoring.records(0, "", 0, 0, page);
        assertEq(got.length, 0);
    }

    /// Ids go on from the stored ones, and the word that counts them holds the rest.
    function test_a_registry_that_left_stored_numbers_every_call_and_status_change() public {
        vm.expectEmit(address(anchoring));
        emit IAnchoring.AddRecord(alice, EVENTS, 2, 1, CHECKSUM);
        vm.expectEmit(address(anchoring));
        emit IAnchoring.RecordData(
            EVENTS, keccak256(bytes(CHECKSUM)), 2, CHECKSUM, URI, "cite-canonical-v1", '{"cluster":8857414}', "Active"
        );
        _as(alice);
        assertEq(anchoring.addRecord(_record(EVENTS, CHECKSUM)), 2);
        _as(alice);
        assertEq(anchoring.addRecord(_record(EVENTS, CHECKSUM)), 3);

        // A version from before the registry left stored mode.
        vm.expectEmit(address(anchoring));
        emit IAnchoring.UpdateRecordStatus(alice, EVENTS, 1, 2, "Superseded");
        vm.expectEmit(address(anchoring));
        emit IAnchoring.StatusChange(EVENTS, 1);
        _as(alice);
        anchoring.updateRecordStatus(EVENTS, 1, 2, "Superseded");
        // No record has the id, the stored one has two versions, and one anchored since has one.
        uint64[2][3] memory missing = [[uint64(4), 1], [uint64(1), 3], [uint64(2), 2]];
        for (uint256 i = 0; i < missing.length; i++) {
            _as(alice);
            vm.expectRevert("record does not exist");
            anchoring.updateRecordStatus(EVENTS, missing[i][0], missing[i][1], "Revoked");
        }

        bytes32 counts = vm.load(address(anchoring), keccak256(abi.encode(uint256(EVENTS), uint256(5))));
        assertEq(uint256(counts), 3 | 1 << 64 | 2 << 128, "records, status changes, mode");
    }

    /// One read names the leaf that holds a version's status now. A stored status needs none.
    function test_a_version_names_its_last_status_change() public {
        _add(EVENTS, CHECKSUM);
        assertEq(anchoring.lastStatusChange(EVENTS, 2, 1), 0, "as anchored");

        uint64[2][3] memory changed = [[uint64(1), 2], [uint64(2), 1], [uint64(1), 2]];
        for (uint256 i = 0; i < changed.length; i++) {
            _as(alice);
            anchoring.updateRecordStatus(EVENTS, changed[i][0], changed[i][1], "Disputed");
        }
        assertEq(anchoring.lastStatusChange(EVENTS, 1, 2), 3);
        assertEq(anchoring.lastStatusChange(EVENTS, 2, 1), 2);
        assertEq(anchoring.lastStatusChange(EVENTS, 1, 1), 0, "the record's other version");

        for (uint64 id = STORED; id <= COMPACT; id++) {
            _as(alice);
            anchoring.updateRecordStatus(id, 1, 2, "Revoked");
        }
        assertEq(anchoring.lastStatusChange(COMPACT, 1, 2), 1);
        assertEq(anchoring.lastStatusChange(STORED, 1, 2), 0, "its status is in storage");
    }

    /// A record's role anchors its checksum in any mode, and sets a status only where the
    /// registry can tell which record that is.
    function test_a_record_role_sets_a_status_only_in_a_registry_that_stores() public {
        for (uint64 id = 1; id <= 3; id++) {
            _as(alice);
            anchoring.grantRole(id, CHECKSUM, bob, "editor");
            _as(bob);
            anchoring.addRecord(_record(id, CHECKSUM));
            _as(bob);
            if (id != STORED) vm.expectRevert("unauthorized");
            anchoring.updateRecordStatus(id, 1, 1, "Revoked");
        }

        // A role for a checksum never anchored: refused where the registry can tell.
        for (uint64 id = 1; id <= 3; id++) {
            _as(alice);
            if (id != EVENTS) vm.expectRevert("record does not exist in registry");
            anchoring.grantRole(id, OTHER, bob, "editor");
        }
        // A compact registry tells by its word for the checksum.
        _add(COMPACT, OTHER);
        _as(alice);
        anchoring.grantRole(COMPACT, OTHER, bob, "editor");
    }

    function test_a_compact_registry_names_the_latest_record_of_a_checksum() public {
        (uint64 recordId, uint64 timestamp, bytes16 contentHash) = anchoring.latest(COMPACT, CHECKSUM);
        assertEq(recordId, 1, "stored before it was compact");
        assertEq(timestamp, 0);
        assertEq(contentHash, bytes16(0));
        (recordId,,) = anchoring.latest(COMPACT, OTHER);
        assertEq(recordId, 0, "never anchored");

        bytes16 content =
            bytes16(keccak256(abi.encode(OTHER, URI, "cite-canonical-v1", '{"cluster":8857414}', "Active")));
        vm.warp(AT + 7);
        _add(COMPACT, OTHER);
        (recordId, timestamp, contentHash) = anchoring.latest(COMPACT, OTHER);
        assertEq(recordId, 2);
        assertEq(timestamp, AT + 7);
        assertEq(contentHash, content);

        // Anchored again, the stored record's checksum has a new latest.
        _add(COMPACT, CHECKSUM);
        (recordId,,) = anchoring.latest(COMPACT, CHECKSUM);
        assertEq(recordId, 3);

        vm.expectRevert("registry is not compact");
        anchoring.latest(STORED, CHECKSUM);
        vm.expectRevert("registry is not compact");
        anchoring.latest(EVENTS, CHECKSUM);
    }

    /// Reads nothing but the logs, each block's time and the peaks. What a registry stores is no
    /// leaf, and its events lack the `RecordData` or `StatusChange` that marks one.
    function test_the_events_alone_prove_every_leaf() public {
        vm.recordLogs();
        _add(EVENTS, CHECKSUM);
        _add(STORED, OTHER);
        vm.warp(AT + 1);
        _add(COMPACT, OTHER);
        _as(alice);
        anchoring.updateRecordStatus(STORED, 1, 1, "Revoked");
        vm.warp(AT + 2);
        _as(alice);
        anchoring.updateRecordStatus(COMPACT, 1, 2, "Superseded"); // a version from before
        vm.warp(AT + 3);
        _add(EVENTS, CHECKSUM);
        vm.warp(AT + 4);
        _as(alice);
        anchoring.updateRecordStatus(EVENTS, 3, 1, "Revoked");

        bytes32[] memory commitments = _commitments(vm.getRecordedLogs());
        (uint64 leafCount, bytes32[] memory peaks, bytes32 root) = anchoring.mmrState();
        assertEq(leafCount, 5);
        assertEq(commitments.length, 5);
        assertEq(root, Proofs.root(commitments));
        for (uint256 leaf = 0; leaf < 5; leaf++) {
            bytes32[] memory siblings = Proofs.prove(commitments, leaf);
            assertTrue(Proofs.verify(commitments[leaf], leaf, siblings, leafCount, peaks));
        }
    }

    /// The leaves the logs describe, as `IAnchoring.mmrState` documents them. The test's leaves
    /// are a second apart, so a leaf's place is its time.
    function _commitments(Vm.Log[] memory logs) private pure returns (bytes32[] memory out) {
        out = new bytes32[](logs.length);
        uint256 n = 0;
        address caller;
        for (uint256 i = 0; i < logs.length; i++) {
            Vm.Log memory log = logs[i];
            if (log.topics[0] == IAnchoring.AddRecord.selector) {
                caller = address(uint160(uint256(log.topics[1])));
            } else if (log.topics[0] == IAnchoring.RecordData.selector) {
                // The strings are the event's whole data, so it is the content's encoding.
                bytes32 content = keccak256(log.data);
                out[n] = keccak256(abi.encode(bytes32("record"), log.topics[1], log.topics[3], caller, AT + n, content));
                n++;
            } else if (log.topics[0] == IAnchoring.StatusChange.selector) {
                // It follows the `UpdateRecordStatus` it numbers.
                Vm.Log memory set = logs[i - 1];
                (, uint64 recordId, uint64 index, string memory status) =
                    abi.decode(set.data, (uint64, uint64, uint64, string));
                out[n] = keccak256(
                    abi.encode(
                        bytes32("status"),
                        log.topics[1],
                        abi.decode(log.data, (uint64)),
                        recordId,
                        index,
                        set.topics[1],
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

    /// The registry's counts, the leaf count and a peak; a compact registry's word for the
    /// checksum too, and a status change its version's last change. A stored record is the
    /// thirteen slots it always was.
    function test_what_a_record_and_a_status_change_write_in_each_mode() public {
        _add(EVENTS, "a");
        assertEq(_writes(EVENTS, "b"), 3);
        assertEq(_writes(COMPACT, "b"), 4);
        assertGe(_writes(STORED, "b"), 13);

        vm.record();
        _as(alice);
        anchoring.updateRecordStatus(EVENTS, 2, 1, "Revoked");
        assertEq(_written(), 4);
    }

    function _writes(uint64 registryId, string memory checksum) private returns (uint256) {
        vm.record();
        _add(registryId, checksum);
        return _written();
    }

    /// How many slots the recorded calls wrote: a slot written twice counts once.
    function _written() private view returns (uint256 slots) {
        (, bytes32[] memory writes) = vm.accesses(address(anchoring));
        for (uint256 i = 0; i < writes.length; i++) {
            uint256 j = 0;
            while (j < i && writes[j] != writes[i]) j++;
            if (j == i) slots++;
        }
    }

    function _add(uint64 registryId, string memory checksum) private {
        _as(alice);
        anchoring.addRecord(_record(registryId, checksum));
    }
}
