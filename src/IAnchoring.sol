// SPDX-License-Identifier: LGPL-3.0-only
pragma solidity ^0.8.28;

/// @title IAnchoring
/// @notice The x/anchoring precompile's interface, copied from `HumanABI` in the chain's
///         `x/anchoring/precompile/anchoring.go`. Any change to a type or its order moves a
///         selector; `test/Selectors.t.sol` pins them.
/// @dev Anyone may create a registry under any name and anchor any checksum in it, so a match
///      by name or checksum vouches for nothing: filter by the registries you trust.
interface IAnchoring {
    /// @param timestamp The block time, set by the chain, in Go's `time.Time.String()` form.
    /// @param isLatest Whether this is the newest version of its checksum.
    struct Record {
        string uri;
        string checksum;
        string checksumAlgo;
        string metadata;
        string timestamp;
        string status;
        uint64 recordId;
        uint64 index;
        bool isLatest;
        uint64 registryId;
    }

    /// @param creator The creator's bech32 address.
    /// @param createdAt The block time, formatted like `Record.timestamp`.
    struct Registry {
        uint64 id;
        string name;
        string description;
        string creator;
        string createdAt;
        string metadata;
    }

    /// The Cosmos paging pair. `key`/`nextKey` are a cursor `registries` and the unfiltered
    /// `records` page use. Every other page refuses a key and pages by `offset` alone: raise it
    /// until a page comes back empty. Pin every call of a walk to one block to read one snapshot.
    /// `countTotal` is ignored and only `registries` honours `reverse`. 200 rows at the field
    /// limits cost about 74M gas, past reth's default 50M `eth_call` cap; the default 50 stay
    /// under 17M.
    struct PageRequest {
        bytes key;
        uint64 offset;
        uint64 limit;
        bool countTotal;
        bool reverse;
    }

    struct PageResponse {
        bytes nextKey;
        uint64 total;
    }

    /// What a registry keeps of each record anchored from then on. `Stored` keeps all of it, as
    /// the precompile did. `Compact` and `Events` put its content in `RecordData`, under the
    /// root `mmrState` returns; `Compact` also keeps one word a checksum, which `latest` reads.
    /// A registry that left `Stored` differs from one that has not: every `addRecord` is a new
    /// record, at index 1, and the highest id of a checksum is its latest; `records` does not
    /// answer for it; and changing a status takes a registry role, not a record's.
    enum Mode {
        Stored,
        Compact,
        Events
    }

    /// @dev Copied from `HumanABI` too: a changed signature moves topic0, and log filters
    ///      stop matching without an error.
    event AddRegistry(address indexed caller, uint64 registryId, string name);
    event AddRecord(address indexed caller, uint64 registryId, uint64 recordId, uint64 index, string checksum);
    event UpdateRecordStatus(address indexed caller, uint64 registryId, uint64 recordId, uint64 index, string status);
    /// The content of a record its registry does not store.
    event RecordData(
        uint64 indexed registryId,
        bytes32 indexed checksumHash,
        uint64 indexed recordId,
        string checksum,
        string uri,
        string checksumAlgo,
        string metadata,
        string status
    );
    /// Follows the `UpdateRecordStatus` of a status change the tree holds, with its number in the
    /// registry. A registry that stores its records emits that event alone.
    event StatusChange(uint64 indexed registryId, uint64 change);
    event SetMode(address indexed caller, uint64 registryId, Mode mode);
    event GrantRole(address indexed caller, uint64 registryId, string checksum, address account, string role);
    event RevokeRole(address indexed caller, uint64 registryId, string checksum, address account, string role);

    function addRegistry(string calldata name, string calldata description, string calldata metadata)
        external
        returns (uint64 registryId);

    function addRecord(Record calldata record) external returns (uint64 recordId);

    /// @notice `addRecord` for each record of `batch`, in order, in one call: all of them or none.
    function addRecords(Record[] calldata batch) external;

    /// @notice Sets the status of any version, not only the latest. An admin or editor can change it
    ///         again at any time, so read its history from the `UpdateRecordStatus` events.
    function updateRecordStatus(uint64 registryId, uint64 recordId, uint64 index, string calldata status) external;

    /// @notice A registry admin's call: moves the registry to a mode that keeps less, for good.
    ///         What it stored stays in storage, where `records` no longer reads it.
    function setMode(uint64 registryId, Mode mode) external;

    function registryMode(uint64 registryId) external view returns (Mode);

    /// @notice A compact registry's newest record of a checksum: its id, the block time it was
    ///         anchored at, and the first 16 bytes of
    ///         `keccak256(abi.encode(checksum, uri, checksumAlgo, metadata, status))`. All zero
    ///         for a checksum never anchored; the id alone for one the registry stored before.
    function latest(uint64 registryId, string calldata checksum)
        external
        view
        returns (uint64 recordId, uint64 timestamp, bytes16 contentHash);

    /// @notice The Merkle Mountain Range over every record and status change of the registries
    ///         that left `Mode.Stored`: its `peaks` from the highest down, and the `root` over them.
    /// @dev `MMR` has the hashing. Each `RecordData`, and each `UpdateRecordStatus` that a
    ///      `StatusChange` follows, is a leaf, in log order, so the events alone prove any of them.
    ///      A leaf commits to
    ///      `keccak256(abi.encode(bytes32("record"), registryId, recordId, caller, timestamp,
    ///      keccak256(abi.encode(checksum, uri, checksumAlgo, metadata, status))))` or
    ///      `keccak256(abi.encode(bytes32("status"), registryId, change, recordId, index, caller,
    ///      timestamp, keccak256(bytes(status))))`, `timestamp` being the block's in seconds and
    ///      `change` the number in `StatusChange`, counted in the registry from 1. No single proof
    ///      shows that a leaf does not exist: for that a client needs every leaf of the registry,
    ///      up to the counts its word of `_recordCount` holds. Ids the registry stored count there
    ///      too and have no leaf. A later status change of a version is the exception, which
    ///      `lastStatusChange` rules out.
    function mmrState() external view returns (uint64 leafCount, bytes32[] memory peaks, bytes32 root);

    /// @notice The number of the last status change of a record's version, whose leaf holds the
    ///         status it has now; zero if it has had none since its registry left `Mode.Stored`.
    function lastStatusChange(uint64 registryId, uint64 recordId, uint64 index) external view returns (uint64 change);

    /// @notice With no filter a page can end short or empty with `nextKey` set: send it back, with
    ///         offset 0, until it comes back empty. Records added behind the cursor are missed.
    ///         Only for registries in `Mode.Stored`: another one reverts by id, and the pages over
    ///         every registry leave it out.
    function records(
        uint64 registryId,
        string calldata checksum,
        uint64 recordId,
        uint64 index,
        PageRequest calldata pagination
    ) external view returns (Record[] memory recordsOut, PageResponse memory paginationOut);

    function registries(uint64 registryId, PageRequest calldata pagination)
        external
        view
        returns (Registry[] memory registriesOut, PageResponse memory paginationOut);

    /// @notice Exact match only: `matchMode` 0 or 1. Prefix (2), suffix (3) and contains (4)
    ///         were a node-local index; on chain they revert and stay an off-chain search.
    ///         The match folds ASCII case, as that index folded every name.
    function registriesByName(string calldata name, uint8 matchMode, PageRequest calldata pagination)
        external
        view
        returns (Registry[] memory registriesOut, PageResponse memory paginationOut);

    function grantRole(uint64 registryId, string calldata checksum, address account, string calldata role) external;

    function revokeRole(uint64 registryId, string calldata checksum, address account, string calldata role) external;
}
