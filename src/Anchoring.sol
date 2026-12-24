// SPDX-License-Identifier: LGPL-3.0-only
pragma solidity ^0.8.28;

import {AnchoringRBAC} from "./AnchoringRBAC.sol";
import {Bech32} from "./Bech32.sol";
import {GoTime} from "./GoTime.sol";
import {IAnchoring} from "./IAnchoring.sol";
import {MMR} from "./MMR.sol";
import {Roles} from "./Roles.sol";
import {UUPSUpgradeable} from "solady/utils/UUPSUpgradeable.sol";

/// @title Anchoring
/// @notice x/anchoring with its registries and roles in EVM storage. Its records are in events,
///         under the root of one Merkle Mountain Range.
/// @dev Each method names the keeper function it ports. A caller sees eight differences: no
///      `records` or `registriesByName`, which `anchoring_` RPC methods answer off chain; a new
///      record for a checksum the registry already has, as nothing here looks one up; a record
///      role that does not reach `updateRecordStatus` and may name a checksum never anchored;
///      timestamps with no sub-second part, shorter revert strings where one formats a value, a
///      call carrying value refused by Tempo before it runs, no role for the zero address, and no
///      EOA gate: the one the precompile had closed an IBC callback path this chain lacks.
///      The storage layout is the migration's interface; `test/StorageLayout.t.sol` pins it.
///      It runs behind an ERC-1967 proxy at `0x…0a00`, which the owner upgrades; called at its
///      own address it answers nothing but `proxiableUUID`.
contract Anchoring is IAnchoring, AnchoringRBAC, UUPSUpgradeable {
    using MMR for MMR.Tree;

    string internal constant HRP = "nvnm"; // the bech32 prefix of `Registry.creator`

    /// Field limits in bytes, from `types/record_validation.go` and `types/registry_validation.go`.
    uint256 internal constant MAX_CHECKSUM = 64;
    uint256 internal constant MAX_CHECKSUM_ALGO = 128;
    uint256 internal constant MAX_URI = 2048;
    uint256 internal constant MAX_METADATA = 2048;
    uint256 internal constant MAX_STATUS = 64;
    uint256 internal constant MAX_NAME = 128;
    uint256 internal constant MAX_DESCRIPTION = 2048;

    /// Paging, from `keeper/query.go`.
    uint64 internal constant DEFAULT_PAGE_LIMIT = 50;
    uint64 internal constant MAX_PAGE_LIMIT = 200;

    /// What a leaf commits to; `IAnchoring.mmrState` spells out each.
    bytes32 internal constant RECORD_LEAF = "record";
    bytes32 internal constant STATUS_LEAF = "status";

    /// ERC-173's, which the precompile did not have.
    event OwnershipTransferred(address indexed previousOwner, address indexed newOwner);

    /// Where the admin used to be stored. The migration still writes it and nothing reads it, so
    /// `_registryCount` keeps the offset the dump and the explorer expect.
    address private _formerAdmin;

    /// `RegistryCount`. Ids run `1..count` with no gaps, which paging relies on and the
    /// migration guarantees.
    uint64 internal _registryCount;

    /// A registry's newest record id, where earlier builds kept `RecordsCountByRegistry`, and
    /// beside it how many status changes it has had since records left storage.
    struct Counts {
        uint64 records;
        uint64 statuses;
    }

    mapping(uint64 => Registry) internal _registries; // `Registries`
    mapping(uint64 => Counts) internal _recordCount;

    /// Slots 6 to 10, where earlier builds kept each record's latest index, the records, their ids
    /// by checksum, and registries by checksum and by name. What they wrote is still there for a
    /// node to read, so nothing else may use the slots.
    uint256[5] private _formerRecords;

    /// The module's admin, who may grant a registry admin without holding the role. Genesis or a
    /// fork names the first, in a slot past every one the migration writes.
    address internal _owner;

    /// Every record and status change since this build, as leaves in the order of their events.
    MMR.Tree internal _tree;

    modifier onlyOwner() {
        require(msg.sender == _owner, "sender not the owner");
        _;
    }

    // ---- transactions ----

    /// @inheritdoc IAnchoring
    /// @dev `keeper.AddRegistry`. The creator is granted admin unchecked: nobody holds the role yet.
    function addRegistry(string calldata name, string calldata description, string calldata metadata)
        external
        onlyProxy
        returns (uint64 registryId)
    {
        require(bytes(name).length != 0, "name cannot be empty");
        require(bytes(name).length <= MAX_NAME, "name exceeds max length");
        require(bytes(description).length <= MAX_DESCRIPTION, "description exceeds max length");
        require(bytes(metadata).length <= MAX_METADATA, "metadata exceeds max length");

        registryId = _registryCount + 1;
        Registry storage registry = _registries[registryId];
        registry.id = registryId;
        registry.name = name;
        registry.description = description;
        registry.creator = Bech32.encode(HRP, bytes20(msg.sender));
        registry.createdAt = GoTime.format(block.timestamp);
        registry.metadata = metadata;

        bytes32 adminRole = Roles.forRegistry(registryId, Roles.ADMIN);
        _setRoleAdmin(adminRole, adminRole);
        _grantRoleUnchecked(adminRole, msg.sender);

        _registryCount = registryId;

        emit AddRegistry(msg.sender, registryId, name);
    }

    /// @inheritdoc IAnchoring
    /// @dev `keeper.AddRecord`, less its lookup of the checksum: each call is a new record, at
    ///      index 1.
    function addRecord(Record calldata record) external onlyProxy returns (uint64 recordId) {
        _validateRecordForCreate(record);

        uint64 registryId = record.registryId;
        require(_registries[registryId].id != 0, "registry does not exist");
        _checkPermission(msg.sender, registryId, record.checksum);

        recordId = ++_recordCount[registryId].records;
        bytes32 content =
            keccak256(abi.encode(record.checksum, record.uri, record.checksumAlgo, record.metadata, record.status));
        _tree.append(keccak256(abi.encode(RECORD_LEAF, registryId, recordId, msg.sender, block.timestamp, content)));

        emit AddRecord(msg.sender, registryId, recordId, 1, record.checksum);
        emit RecordData(
            registryId,
            keccak256(bytes(record.checksum)),
            recordId,
            record.checksum,
            record.uri,
            record.checksumAlgo,
            record.metadata,
            record.status
        );
    }

    /// @inheritdoc IAnchoring
    /// @dev `keeper.UpdateRecordStatus`. Nothing here says which checksum an id is, so only a
    ///      registry role reaches a record, nor how many versions one from an earlier build has.
    function updateRecordStatus(uint64 registryId, uint64 recordId, uint64 index, string calldata status)
        external
        onlyProxy
    {
        // `MsgUpdateRecordStatus.ValidateBasic`'s order, which decides the error a caller sees.
        require(recordId != 0, "record ID cannot be zero");
        _validateStatus(status);
        require(registryId != 0, "registry ID cannot be zero");
        require(index != 0, "index cannot be zero");

        Counts storage counts = _recordCount[registryId];
        require(recordId <= counts.records, "record does not exist");
        _checkPermission(msg.sender, registryId, "");
        bytes32 content = keccak256(bytes(status));
        // Numbered, so a client with every change up to the count knows none is missing.
        uint64 change = ++counts.statuses;
        _tree.append(
            keccak256(
                abi.encode(STATUS_LEAF, registryId, change, recordId, index, msg.sender, block.timestamp, content)
            )
        );

        emit UpdateRecordStatus(msg.sender, registryId, recordId, index, status);
        emit StatusChange(registryId, change);
    }

    /// @inheritdoc IAnchoring
    /// @dev `msgServer.GrantRole`. A checksum scopes the role to that record; either way the
    ///      registry's admin role administers it.
    function grantRole(uint64 registryId, string calldata checksum, address account, string calldata role)
        external
        onlyProxy
    {
        _validateRoleRequest(registryId, checksum, role);
        // A zero holder would count toward the last-admin guard and act for nobody.
        require(account != address(0), "account cannot be the zero address");
        bool recordScoped = _ensureRoleScopeExists(registryId, checksum);

        bytes32 role_ = _scopedRole(registryId, checksum, role, recordScoped);
        _setRoleAdmin(role_, Roles.forRegistry(registryId, Roles.ADMIN));

        // Break-glass: the owner may seed a registry admin, and nothing else.
        if (!recordScoped && _isAdmin(role) && msg.sender == _owner) {
            _grantRoleUnchecked(role_, account);
        } else {
            _grantRole(role_, account, msg.sender);
        }

        emit GrantRole(msg.sender, registryId, checksum, account, role);
    }

    /// @inheritdoc IAnchoring
    /// @dev `msgServer.RevokeRole`, with its checks in the module's order.
    function revokeRole(uint64 registryId, string calldata checksum, address account, string calldata role)
        external
        onlyProxy
    {
        // The precompile checks the role before `ValidateBasic`, so a caller sees it first.
        require(bytes(role).length != 0, "role cannot be empty");
        _validateRoleRequest(registryId, checksum, role);
        bool recordScoped = _ensureRoleScopeExists(registryId, checksum);

        bytes32 role_ = _scopedRole(registryId, checksum, role, recordScoped);
        require(hasRole(role_, account), "address does not have the specified role");

        // A registry without an admin could never be administered again.
        if (!recordScoped && _isAdmin(role)) {
            require(!_isSoleAdmin(Roles.forRegistry(registryId, Roles.ADMIN)), "cannot revoke the last registry admin");
        }

        _revokeRole(role_, account, msg.sender);

        emit RevokeRole(msg.sender, registryId, checksum, account, role);
    }

    /// @dev `msgServer.UpdateParams`, in one step as ERC-173 has it. Zero is refused: it would
    ///      freeze the break-glass and upgrades, and nothing here could name an owner again.
    ///      Roles stay: an admin the old owner seeded, itself included, keeps it until revoked.
    function transferOwnership(address newOwner) external onlyProxy onlyOwner {
        require(newOwner != address(0), "new owner is the zero address");
        _owner = newOwner;

        emit OwnershipTransferred(msg.sender, newOwner);
    }

    function _authorizeUpgrade(address) internal view override onlyOwner {}

    // ---- queries ----

    function owner() external view onlyProxy returns (address) {
        return _owner;
    }

    /// @inheritdoc IAnchoring
    function mmrState() external view onlyProxy returns (uint64 leafCount, bytes32[] memory peaks, bytes32 root) {
        return _tree.state();
    }

    /// @inheritdoc IAnchoring
    /// @dev `queryServer.Registries`, paged by `query.CollectionPaginate`: the one real cursor
    ///      (the next id, 8 bytes big-endian), and the one page that honours `reverse`.
    function registries(uint64 registryId, PageRequest calldata pagination)
        external
        view
        onlyProxy
        returns (Registry[] memory registriesOut, PageResponse memory paginationOut)
    {
        if (registryId != 0) {
            require(_registries[registryId].id != 0, "registry does not exist");
            registriesOut = new Registry[](1);
            registriesOut[0] = _registries[registryId];
            return (registriesOut, paginationOut);
        }

        (uint64 offset, uint64 limit) = _page(pagination);
        require(
            offset == 0 || pagination.key.length == 0, "invalid request, either offset or key is expected, got both"
        );

        uint64 total = _registryCount;
        bool reverse = pagination.reverse;

        uint64 start;
        if (pagination.key.length != 0) {
            start = _decodeCursor(pagination.key);
        } else {
            if (offset >= total) return (new Registry[](0), paginationOut);
            start = reverse ? total - offset : offset + 1;
        }
        if (start == 0 || start > total) return (new Registry[](0), paginationOut);

        uint64 available = reverse ? start : total - start + 1;
        uint64 n = available < limit ? available : limit;

        registriesOut = new Registry[](n);
        for (uint64 i = 0; i < n; i++) {
            registriesOut[i] = _registries[reverse ? start - i : start + i];
        }
        if (available > n) {
            paginationOut.nextKey = abi.encodePacked(reverse ? start - n : start + n);
        }
    }

    // ---- gates and validation ----

    /// `types.ValidateRecordForCreate`.
    function _validateRecordForCreate(Record calldata record) private pure {
        require(bytes(record.checksum).length != 0, "checksum cannot be empty");
        require(bytes(record.checksumAlgo).length != 0, "checksum algorithm cannot be empty");
        require(bytes(record.uri).length != 0, "uri cannot be empty");
        // The module rejects "{}" as empty metadata too.
        require(
            bytes(record.metadata).length != 0 && keccak256(bytes(record.metadata)) != keccak256("{}"),
            "metadata cannot be empty"
        );
        require(record.registryId != 0, "registry ID cannot be zero");

        require(bytes(record.checksum).length <= MAX_CHECKSUM, "checksum exceeds max length");
        require(bytes(record.checksumAlgo).length <= MAX_CHECKSUM_ALGO, "checksum algorithm exceeds max length");
        require(bytes(record.uri).length <= MAX_URI, "uri exceeds max length");
        require(bytes(record.metadata).length <= MAX_METADATA, "metadata exceeds max length");
        _validateStatus(record.status);
    }

    /// `types.ValidateRecordStatus`.
    function _validateStatus(string calldata status) private pure {
        require(bytes(status).length != 0, "status cannot be empty");
        require(bytes(status).length <= MAX_STATUS, "status exceeds max length");
    }

    /// `MsgGrantRole`/`MsgRevokeRole.ValidateBasic`, in their order.
    function _validateRoleRequest(uint64 registryId, string calldata checksum, string calldata role) private pure {
        require(registryId != 0, "registry ID cannot be zero");
        require(bytes(checksum).length <= MAX_CHECKSUM, "checksum exceeds max length");
        require(bytes(role).length != 0, "role cannot be empty");
    }

    /// `msgServer.ensureRoleScopeExists`, returning whether the role is record-scoped. Whether the
    /// record exists is not known here.
    function _ensureRoleScopeExists(uint64 registryId, string calldata checksum)
        private
        view
        returns (bool recordScoped)
    {
        require(_registries[registryId].id != 0, "registry does not exist");
        return _isRecordScoped(registryId, checksum);
    }

    /// `keeper.checkPermission`: any of the registry's roles or the record's. The keeper tries the
    /// record's first; either order answers the same, and a registry role is the usual hit.
    function _checkPermission(address sender, uint64 registryId, string memory checksum) private view {
        (bytes32 admin, bytes32 editor) = Roles.bothForRegistry(registryId);
        if (hasRole(admin, sender) || hasRole(editor, sender)) return;
        if (bytes(checksum).length != 0) {
            (bytes32 recordAdmin, bytes32 recordEditor) = Roles.bothForRecord(registryId, checksum);
            if (hasRole(recordAdmin, sender) || hasRole(recordEditor, sender)) return;
        }
        revert("unauthorized");
    }

    /// `msgServer.isRecordRole`.
    function _isRecordScoped(uint64 registryId, string calldata checksum) private pure returns (bool) {
        return registryId != 0 && bytes(checksum).length != 0;
    }

    /// `msgServer.scopedRole`.
    function _scopedRole(uint64 registryId, string calldata checksum, string calldata role, bool recordScoped)
        private
        pure
        returns (bytes32)
    {
        return recordScoped ? Roles.forRecord(registryId, checksum, role) : Roles.forRegistry(registryId, role);
    }

    function _isAdmin(string calldata role) private pure returns (bool) {
        return keccak256(bytes(role)) == keccak256(bytes(Roles.ADMIN));
    }

    // ---- paging ----

    /// `queryServer.sanitizePageRequest`. `countTotal` is ignored, as there.
    function _page(PageRequest calldata pagination) private pure returns (uint64 offset, uint64 limit) {
        offset = pagination.offset;
        limit = pagination.limit == 0 ? DEFAULT_PAGE_LIMIT : pagination.limit;
        if (limit > MAX_PAGE_LIMIT) limit = MAX_PAGE_LIMIT;
    }

    /// The SDK's cursor for a `uint64` key: 8 bytes, big-endian.
    function _decodeCursor(bytes calldata key) private pure returns (uint64) {
        require(key.length == 8, "invalid pagination key");
        // forge-lint: disable-next-line(unsafe-typecast)
        return uint64(bytes8(key));
    }
}
