package sqlite3

import "core:c"
import "core:mem"

SQLITE_VERSION :: "3.55.0"
SQLITE_VERSION_NUMBER :: 3055000
SQLITE_SOURCE_ID :: "2026-12-07 14:18:39 c63252be05c68d554991a6c822b67595ea358916c16f2c27d1c611000e56a985"

Sqlite3 :: struct {}
Stmt :: struct {}
Value :: struct {}
Context :: struct {}
Blob :: struct {}
Backup :: struct {}
Mutex :: struct {}
Str :: struct {}
PCache :: struct {}

Int64 :: i64
UInt64 :: u64
Filename :: cstring
RTree_Dbl :: f64

Result_Code :: enum c.int {
	OK                       = 0,
	ERROR                    = 1,
	INTERNAL                 = 2,
	PERM                     = 3,
	ABORT                    = 4,
	BUSY                     = 5,
	LOCKED                   = 6,
	NOMEM                    = 7,
	READONLY                 = 8,
	INTERRUPT                = 9,
	IOERR                    = 10,
	CORRUPT                  = 11,
	NOTFOUND                 = 12,
	FULL                     = 13,
	CANTOPEN                 = 14,
	PROTOCOL                 = 15,
	EMPTY                    = 16,
	SCHEMA                   = 17,
	TOOBIG                   = 18,
	CONSTRAINT               = 19,
	MISMATCH                 = 20,
	MISUSE                   = 21,
	NOLFS                    = 22,
	AUTH                     = 23,
	FORMAT                   = 24,
	RANGE                    = 25,
	NOTADB                   = 26,
	NOTICE                   = 27,
	WARNING                  = 28,
	ROW                      = 100,
	DONE                     = 101,
	ERROR_MISSING_COLLSEQ    = 1 | (1 << 8),
	ERROR_RETRY              = 1 | (2 << 8),
	ERROR_SNAPSHOT           = 1 | (3 << 8),
	ERROR_RESERVESIZE        = 1 | (4 << 8),
	ERROR_KEY                = 1 | (5 << 8),
	ERROR_UNABLE             = 1 | (6 << 8),
	IOERR_READ               = 10 | (1 << 8),
	IOERR_SHORT_READ         = 10 | (2 << 8),
	IOERR_WRITE              = 10 | (3 << 8),
	IOERR_FSYNC              = 10 | (4 << 8),
	IOERR_DIR_FSYNC          = 10 | (5 << 8),
	IOERR_TRUNCATE           = 10 | (6 << 8),
	IOERR_FSTAT              = 10 | (7 << 8),
	IOERR_UNLOCK             = 10 | (8 << 8),
	IOERR_RDLOCK             = 10 | (9 << 8),
	IOERR_DELETE             = 10 | (10 << 8),
	IOERR_BLOCKED            = 10 | (11 << 8),
	IOERR_NOMEM              = 10 | (12 << 8),
	IOERR_ACCESS             = 10 | (13 << 8),
	IOERR_CHECKRESERVEDLOCK  = 10 | (14 << 8),
	IOERR_LOCK               = 10 | (15 << 8),
	IOERR_CLOSE              = 10 | (16 << 8),
	IOERR_DIR_CLOSE          = 10 | (17 << 8),
	IOERR_SHMOPEN            = 10 | (18 << 8),
	IOERR_SHMSIZE            = 10 | (19 << 8),
	IOERR_SHMLOCK            = 10 | (20 << 8),
	IOERR_SHMMAP             = 10 | (21 << 8),
	IOERR_SEEK               = 10 | (22 << 8),
	IOERR_DELETE_NOENT       = 10 | (23 << 8),
	IOERR_MMAP               = 10 | (24 << 8),
	IOERR_GETTEMPPATH        = 10 | (25 << 8),
	IOERR_CONVPATH           = 10 | (26 << 8),
	IOERR_VNODE              = 10 | (27 << 8),
	IOERR_AUTH               = 10 | (28 << 8),
	IOERR_BEGIN_ATOMIC       = 10 | (29 << 8),
	IOERR_COMMIT_ATOMIC      = 10 | (30 << 8),
	IOERR_ROLLBACK_ATOMIC    = 10 | (31 << 8),
	IOERR_DATA               = 10 | (32 << 8),
	IOERR_CORRUPTFS          = 10 | (33 << 8),
	IOERR_IN_PAGE            = 10 | (34 << 8),
	IOERR_BADKEY             = 10 | (35 << 8),
	IOERR_CODEC              = 10 | (36 << 8),
	LOCKED_SHAREDCACHE       = 6 | (1 << 8),
	LOCKED_VTAB              = 6 | (2 << 8),
	BUSY_RECOVERY            = 5 | (1 << 8),
	BUSY_SNAPSHOT            = 5 | (2 << 8),
	BUSY_TIMEOUT             = 5 | (3 << 8),
	CANTOPEN_NOTEMPDIR       = 14 | (1 << 8),
	CANTOPEN_ISDIR           = 14 | (2 << 8),
	CANTOPEN_FULLPATH        = 14 | (3 << 8),
	CANTOPEN_CONVPATH        = 14 | (4 << 8),
	CANTOPEN_DIRTYWAL        = 14 | (5 << 8),
	CANTOPEN_SYMLINK         = 14 | (6 << 8),
	CORRUPT_VTAB             = 11 | (1 << 8),
	CORRUPT_SEQUENCE         = 11 | (2 << 8),
	CORRUPT_INDEX            = 11 | (3 << 8),
	READONLY_RECOVERY        = 8 | (1 << 8),
	READONLY_CANTLOCK        = 8 | (2 << 8),
	READONLY_ROLLBACK        = 8 | (3 << 8),
	READONLY_DBMOVED         = 8 | (4 << 8),
	READONLY_CANTINIT        = 8 | (5 << 8),
	READONLY_DIRECTORY       = 8 | (6 << 8),
	ABORT_ROLLBACK           = 4 | (2 << 8),
	CONSTRAINT_CHECK         = 19 | (1 << 8),
	CONSTRAINT_COMMITHOOK    = 19 | (2 << 8),
	CONSTRAINT_FOREIGNKEY    = 19 | (3 << 8),
	CONSTRAINT_FUNCTION      = 19 | (4 << 8),
	CONSTRAINT_NOTNULL       = 19 | (5 << 8),
	CONSTRAINT_PRIMARYKEY    = 19 | (6 << 8),
	CONSTRAINT_TRIGGER       = 19 | (7 << 8),
	CONSTRAINT_UNIQUE        = 19 | (8 << 8),
	CONSTRAINT_VTAB          = 19 | (9 << 8),
	CONSTRAINT_ROWID         = 19 | (10 << 8),
	CONSTRAINT_PINNED        = 19 | (11 << 8),
	CONSTRAINT_DATATYPE      = 19 | (12 << 8),
	NOTICE_RECOVER_WAL       = 27 | (1 << 8),
	NOTICE_RECOVER_ROLLBACK  = 27 | (2 << 8),
	NOTICE_RBU               = 27 | (3 << 8),
	WARNING_AUTOINDEX        = 28 | (1 << 8),
	AUTH_USER                = 23 | (1 << 8),
	OK_LOAD_PERMANENTLY      = 0 | (1 << 8),
	OK_SYMLINK               = 0 | (2 << 8),
}

Column_Type :: enum c.int {
	INTEGER = 1,
	FLOAT   = 2,
	TEXT    = 3,
	BLOB    = 4,
	NULL    = 5,
}

Text_Encoding :: enum c.int {
	UTF8          = 1,
	UTF16LE       = 2,
	UTF16BE       = 3,
	UTF16         = 4,
	ANY           = 5,
	UTF16_ALIGNED = 8,
	UTF8_ZT       = 16,
}

SQLITE_DETERMINISTIC  :: 0x000000800
SQLITE_DIRECTONLY     :: 0x000080000
SQLITE_SUBTYPE        :: 0x000100000
SQLITE_INNOCUOUS      :: 0x000200000
SQLITE_RESULT_SUBTYPE :: 0x001000000
SQLITE_SELFORDER1     :: 0x002000000

Lock_Level :: enum c.int {
	NONE      = 0,
	SHARED    = 1,
	RESERVED  = 2,
	PENDING   = 3,
	EXCLUSIVE = 4,
}

Sync_Flags :: c.int
SQLITE_SYNC_NORMAL   :: 0x00002
SQLITE_SYNC_FULL     :: 0x00003
SQLITE_SYNC_DATAONLY :: 0x00010

Access_Mode :: enum c.int {
	EXISTS    = 0,
	READWRITE = 1,
	READ      = 2,
}

Checkpoint_Mode :: enum c.int {
	NOOP     = -1,
	PASSIVE  = 0,
	FULL     = 1,
	RESTART  = 2,
	TRUNCATE = 3,
}

Limit_Category :: enum c.int {
	LENGTH              = 0,
	SQL_LENGTH          = 1,
	COLUMN              = 2,
	EXPR_DEPTH          = 3,
	COMPOUND_SELECT     = 4,
	VDBE_OP             = 5,
	FUNCTION_ARG        = 6,
	ATTACHED            = 7,
	LIKE_PATTERN_LENGTH = 8,
	VARIABLE_NUMBER     = 9,
	TRIGGER_DEPTH       = 10,
	WORKER_THREADS      = 11,
	PARSER_DEPTH        = 12,
	SCHEMA              = 13,
	TRIGGER_STEPS       = 14,
	CTES                = 15,
}

Config_Option :: enum c.int {
	SINGLETHREAD         = 1,
	MULTITHREAD          = 2,
	SERIALIZED           = 3,
	MALLOC               = 4,
	GETMALLOC            = 5,
	SCRATCH              = 6,
	PAGECACHE            = 7,
	HEAP                 = 8,
	MEMSTATUS            = 9,
	MUTEX                = 10,
	GETMUTEX             = 11,
	LOOKASIDE            = 13,
	PCACHE               = 14,
	GETPCACHE            = 15,
	LOG                  = 16,
	URI                  = 17,
	PCACHE2              = 18,
	GETPCACHE2           = 19,
	COVERING_INDEX_SCAN  = 20,
	SQLLOG               = 21,
	MMAP_SIZE            = 22,
	WIN32_HEAPSIZE       = 23,
	PCACHE_HDRSZ         = 24,
	PMASZ                = 25,
	STMTJRNL_SPILL       = 26,
	SMALL_MALLOC         = 27,
	SORTERREF_SIZE       = 28,
	MEMDB_MAXSIZE        = 29,
	ROWID_IN_VIEW        = 30,
}

DB_Config_Option :: enum c.int {
	MAINDBNAME            = 1000,
	LOOKASIDE             = 1001,
	ENABLE_FKEY           = 1002,
	ENABLE_TRIGGER        = 1003,
	ENABLE_FTS3_TOKENIZER = 1004,
	ENABLE_LOAD_EXTENSION = 1005,
	NO_CKPT_ON_CLOSE      = 1006,
	ENABLE_QPSG           = 1007,
	TRIGGER_EQP           = 1008,
	RESET_DATABASE        = 1009,
	DEFENSIVE             = 1010,
	WRITABLE_SCHEMA       = 1011,
	LEGACY_ALTER_TABLE    = 1012,
	DQS_DML               = 1013,
	DQS_DDL               = 1014,
	ENABLE_VIEW           = 1015,
	LEGACY_FILE_FORMAT    = 1016,
	TRUSTED_SCHEMA        = 1017,
	STMT_SCANSTATUS       = 1018,
	REVERSE_SCANORDER     = 1019,
	ENABLE_ATTACH_CREATE  = 1020,
	ENABLE_ATTACH_WRITE   = 1021,
	ENABLE_COMMENTS       = 1022,
	FP_DIGITS             = 1023,
	VDBE_TRACE            = 1024,
}

Status_Op :: enum c.int {
	MEMORY_USED        = 0,
	PAGECACHE_USED     = 1,
	PAGECACHE_OVERFLOW = 2,
	SCRATCH_USED       = 3,
	SCRATCH_OVERFLOW   = 4,
	MALLOC_SIZE        = 5,
	PARSER_STACK       = 6,
	PAGECACHE_SIZE     = 7,
	SCRATCH_SIZE       = 8,
	MALLOC_COUNT       = 9,
}

DB_Status_Op :: enum c.int {
	LOOKASIDE_USED      = 0,
	CACHE_USED          = 1,
	SCHEMA_USED         = 2,
	STMT_USED           = 3,
	LOOKASIDE_HIT       = 4,
	LOOKASIDE_MISS_SIZE = 5,
	LOOKASIDE_MISS_FULL = 6,
	CACHE_HIT           = 7,
	CACHE_MISS          = 8,
	CACHE_WRITE         = 9,
	DEFERRED_FKS        = 10,
	CACHE_USED_SHARED   = 11,
	CACHE_SPILL         = 12,
	TEMPBUF_SPILL       = 13,
}

Stmt_Status_Op :: enum c.int {
	FULLSCAN_STEP = 1,
	SORT          = 2,
	AUTOINDEX     = 3,
	VM_STEP       = 4,
	REPREPARE     = 5,
	RUN           = 6,
	FILTER_MISS   = 7,
	FILTER_HIT    = 8,
	MEMUSED       = 99,
}

Txn_State :: enum c.int {
	NONE  = 0,
	READ  = 1,
	WRITE = 2,
}

Authorizer_Action :: enum c.int {
	CREATE_INDEX        = 1,
	CREATE_TABLE        = 2,
	CREATE_TEMP_INDEX   = 3,
	CREATE_TEMP_TABLE   = 4,
	CREATE_TEMP_TRIGGER = 5,
	CREATE_TEMP_VIEW    = 6,
	CREATE_TRIGGER      = 7,
	CREATE_VIEW         = 8,
	DELETE              = 9,
	DROP_INDEX          = 10,
	DROP_TABLE          = 11,
	DROP_TEMP_INDEX     = 12,
	DROP_TEMP_TABLE     = 13,
	DROP_TEMP_TRIGGER   = 14,
	DROP_TEMP_VIEW      = 15,
	DROP_TRIGGER        = 16,
	DROP_VIEW           = 17,
	INSERT              = 18,
	PRAGMA              = 19,
	READ                = 20,
	SELECT              = 21,
	TRANSACTION         = 22,
	UPDATE              = 23,
	ATTACH              = 24,
	DETACH              = 25,
	ALTER_TABLE         = 26,
	REINDEX             = 27,
	ANALYZE             = 28,
	CREATE_VTABLE       = 29,
	DROP_VTABLE         = 30,
	FUNCTION            = 31,
	SAVEPOINT           = 32,
	COPY                = 0,
	RECURSIVE           = 33,
}

Authorizer_Return :: enum c.int {
	OK     = 0,
	DENY   = 1,
	IGNORE = 2,
}

File_Control_Op :: enum c.int {
	LOCKSTATE             = 1,
	GET_LOCKPROXYFILE     = 2,
	SET_LOCKPROXYFILE     = 3,
	LAST_ERRNO            = 4,
	SIZE_HINT             = 5,
	CHUNK_SIZE            = 6,
	FILE_POINTER          = 7,
	SYNC_OMITTED          = 8,
	WIN32_AV_RETRY        = 9,
	PERSIST_WAL           = 10,
	OVERWRITE             = 11,
	VFSNAME               = 12,
	POWERSAFE_OVERWRITE   = 13,
	PRAGMA                = 14,
	BUSYHANDLER           = 15,
	TEMPFILENAME          = 16,
	MMAP_SIZE             = 18,
	TRACE                 = 19,
	HAS_MOVED             = 20,
	SYNC                  = 21,
	COMMIT_PHASETWO       = 22,
	WIN32_SET_HANDLE      = 23,
	WAL_BLOCK             = 24,
	ZIPVFS                = 25,
	RBU                   = 26,
	VFS_POINTER           = 27,
	JOURNAL_POINTER       = 28,
	WIN32_GET_HANDLE      = 29,
	PDB                   = 30,
	BEGIN_ATOMIC_WRITE    = 31,
	COMMIT_ATOMIC_WRITE   = 32,
	ROLLBACK_ATOMIC_WRITE = 33,
	LOCK_TIMEOUT          = 34,
	DATA_VERSION          = 35,
	SIZE_LIMIT            = 36,
	CKPT_DONE             = 37,
	RESERVE_BYTES         = 38,
	CKPT_START            = 39,
	EXTERNAL_READER       = 40,
	CKSM_FILE             = 41,
	RESET_CACHE           = 42,
	NULL_IO               = 43,
	BLOCK_ON_CONNECT      = 44,
	FILESTAT              = 45,
}

VTab_Config_Option :: enum c.int {
	CONSTRAINT_SUPPORT = 1,
	INNOCUOUS          = 2,
	DIRECTONLY         = 3,
	USES_ALL_SCHEMAS   = 4,
}

Index_Constraint_Op :: enum c.uchar {
	EQ        = 2,
	GT        = 4,
	LE        = 8,
	LT        = 16,
	GE        = 32,
	MATCH     = 64,
	LIKE      = 65,
	GLOB      = 66,
	REGEXP    = 67,
	NE        = 68,
	ISNOT     = 69,
	ISNOTNULL = 70,
	ISNULL    = 71,
	IS        = 72,
	LIMIT     = 73,
	OFFSET    = 74,
	FUNCTION  = 150,
}

Mutex_Type :: enum c.int {
	FAST          = 0,
	RECURSIVE     = 1,
	STATIC_MAIN   = 2,
	STATIC_MEM    = 3,
	STATIC_OPEN   = 4,
	STATIC_PRNG   = 5,
	STATIC_LRU    = 6,
	STATIC_PMEM   = 7,
	STATIC_APP1   = 8,
	STATIC_APP2   = 9,
	STATIC_APP3   = 10,
	STATIC_VFS1   = 11,
	STATIC_VFS2   = 12,
	STATIC_VFS3   = 13,
}

Conflict_Action :: enum c.int {
	ROLLBACK = 1,
	IGNORE   = 2,
	FAIL     = 3,
	ABORT    = 4,
	REPLACE  = 5,
}

Open_Flag :: enum c.int {
	READONLY       = 0,
	READWRITE      = 1,
	CREATE         = 2,
	DELETEONCLOSE  = 3,
	EXCLUSIVE      = 4,
	AUTOPROXY      = 5,
	URI            = 6,
	MEMORY         = 7,
	MAIN_DB        = 8,
	TEMP_DB        = 9,
	TRANSIENT_DB   = 10,
	MAIN_JOURNAL   = 11,
	TEMP_JOURNAL   = 12,
	SUBJOURNAL     = 13,
	SUPER_JOURNAL  = 14,
	NOMUTEX        = 15,
	FULLMUTEX      = 16,
	SHAREDCACHE    = 17,
	PRIVATECACHE   = 18,
	WAL            = 19,
	NOFOLLOW       = 24,
	EXRESCODE      = 25,
}
Open_Flags :: bit_set[Open_Flag; c.int]

Prepare_Flag :: enum c.uint {
	PERSISTENT = 0,
	NORMALIZE  = 1,
	NO_VTAB    = 2,
	DONT_LOG   = 4,
	FROM_DDL   = 5,
}
Prepare_Flags :: bit_set[Prepare_Flag; c.uint]

Trace_Event :: enum c.uint {
	STMT    = 0,
	PROFILE = 1,
	ROW     = 2,
	CLOSE   = 3,
}
Trace_Events :: bit_set[Trace_Event; c.uint]

Serialize_Flag :: enum c.uint {
	NOCOPY = 0,
}
Serialize_Flags :: bit_set[Serialize_Flag; c.uint]

Deserialize_Flag :: enum c.uint {
	FREEONCLOSE = 0,
	RESIZEABLE  = 1,
	READONLY    = 2,
}
Deserialize_Flags :: bit_set[Deserialize_Flag; c.uint]

IOCap_Flag :: enum c.int {
	ATOMIC                = 0,
	ATOMIC512             = 1,
	ATOMIC1K              = 2,
	ATOMIC2K              = 3,
	ATOMIC4K              = 4,
	ATOMIC8K              = 5,
	ATOMIC16K             = 6,
	ATOMIC32K             = 7,
	ATOMIC64K             = 8,
	SAFE_APPEND           = 9,
	SEQUENTIAL            = 10,
	UNDELETABLE_WHEN_OPEN = 11,
	POWERSAFE_OVERWRITE   = 12,
	IMMUTABLE             = 13,
	BATCH_ATOMIC          = 14,
	SUBPAGE_READ          = 15,
}
IOCap_Flags :: bit_set[IOCap_Flag; c.int]

Shm_Lock_Flag :: enum c.int {
	UNLOCK    = 0,
	LOCK      = 1,
	SHARED    = 2,
	EXCLUSIVE = 3,
}
Shm_Lock_Flags :: bit_set[Shm_Lock_Flag; c.int]

Index_Scan_Flag :: enum c.int {
	UNIQUE = 0,
	HEX    = 1,
}
Index_Scan_Flags :: bit_set[Index_Scan_Flag; c.int]

Destructor_Proc :: #type proc "c" (rawptr)
SQLITE_STATIC: Destructor_Proc = nil
SQLITE_TRANSIENT := transmute(Destructor_Proc)(~uintptr(0))

Exec_Callback :: #type proc "c" (arg: rawptr, argc: c.int, argv: [^]cstring, col_names: [^]cstring) -> c.int
Busy_Handler_Proc :: #type proc "c" (arg: rawptr, count: c.int) -> c.int
Progress_Handler_Proc :: #type proc "c" (arg: rawptr) -> c.int
Trace_V2_Callback :: #type proc "c" (mask: Trace_Events, ctx: rawptr, p: rawptr, x: rawptr) -> c.int
Auth_Callback :: #type proc "c" (arg: rawptr, action: Authorizer_Action, p1: cstring, p2: cstring, p3: cstring, p4: cstring) -> Authorizer_Return
Commit_Hook_Proc :: #type proc "c" (arg: rawptr) -> c.int
Rollback_Hook_Proc :: #type proc "c" (arg: rawptr)
Update_Hook_Proc :: #type proc "c" (arg: rawptr, op: Authorizer_Action, db_name: cstring, table_name: cstring, rowid: Int64)
Autovacuum_Pages_Proc :: #type proc "c" (arg: rawptr, zSchema: cstring, nPage: c.uint, nFree: c.uint, nBytePerPage: c.uint) -> c.uint
Collation_Compare_Proc :: #type proc "c" (arg: rawptr, len1: c.int, str1: rawptr, len2: c.int, str2: rawptr) -> c.int
Collation_Needed_Proc :: #type proc "c" (arg: rawptr, db: ^Sqlite3, eTextRep: c.int, name: cstring)
Collation_Needed16_Proc :: #type proc "c" (arg: rawptr, db: ^Sqlite3, eTextRep: c.int, name: rawptr)
Func_Proc :: #type proc "c" (ctx: ^Context, argc: c.int, argv: [^]^Value)
Step_Proc :: #type proc "c" (ctx: ^Context, argc: c.int, argv: [^]^Value)
Final_Proc :: #type proc "c" (ctx: ^Context)
Value_Proc :: #type proc "c" (ctx: ^Context)
Inverse_Proc :: #type proc "c" (ctx: ^Context, argc: c.int, argv: [^]^Value)
Auto_Extension_Proc :: #type proc "c" ()
Wal_Hook_Proc :: #type proc "c" (arg: rawptr, db: ^Sqlite3, db_name: cstring, pages: c.int) -> Result_Code
Syscall_Ptr :: #type proc "c" ()
RTree_Geometry_Proc :: #type proc "c" (geom: ^RTree_Geometry, nCoord: c.int, aCoord: [^]RTree_Dbl, pRes: ^c.int) -> c.int
RTree_Query_Proc :: #type proc "c" (info: ^RTree_Query_Info) -> c.int

File :: struct {
	pMethods: ^IO_Methods,
}

IO_Methods :: struct {
	iVersion:               c.int,
	xClose:                 proc "c" (file: ^File) -> c.int,
	xRead:                  proc "c" (file: ^File, buf: rawptr, iAmt: c.int, iOfst: Int64) -> c.int,
	xWrite:                 proc "c" (file: ^File, buf: rawptr, iAmt: c.int, iOfst: Int64) -> c.int,
	xTruncate:              proc "c" (file: ^File, size: Int64) -> c.int,
	xSync:                  proc "c" (file: ^File, flags: Sync_Flags) -> c.int,
	xFileSize:              proc "c" (file: ^File, pSize: ^Int64) -> c.int,
	xLock:                  proc "c" (file: ^File, level: Lock_Level) -> c.int,
	xUnlock:                proc "c" (file: ^File, level: Lock_Level) -> c.int,
	xCheckReservedLock:     proc "c" (file: ^File, pResOut: ^c.int) -> c.int,
	xFileControl:           proc "c" (file: ^File, op: File_Control_Op, pArg: rawptr) -> c.int,
	xSectorSize:            proc "c" (file: ^File) -> c.int,
	xDeviceCharacteristics: proc "c" (file: ^File) -> IOCap_Flags,
	xShmMap:                proc "c" (file: ^File, iPg: c.int, pgsz: c.int, isWrite: c.int, pp: ^rawptr) -> c.int,
	xShmLock:               proc "c" (file: ^File, offset: c.int, n: c.int, flags: Shm_Lock_Flags) -> c.int,
	xShmBarrier:            proc "c" (file: ^File),
	xShmUnmap:              proc "c" (file: ^File, deleteFlag: c.int) -> c.int,
	xFetch:                 proc "c" (file: ^File, iOfst: Int64, iAmt: c.int, pp: ^rawptr) -> c.int,
	xUnfetch:               proc "c" (file: ^File, iOfst: Int64, p: rawptr) -> c.int,
}

VFS :: struct {
	iVersion:          c.int,
	szOsFile:          c.int,
	mxPathname:        c.int,
	pNext:             ^VFS,
	zName:             cstring,
	pAppData:          rawptr,
	xOpen:             proc "c" (vfs: ^VFS, zName: Filename, file: ^File, flags: Open_Flags, pOutFlags: ^Open_Flags) -> c.int,
	xDelete:           proc "c" (vfs: ^VFS, zName: cstring, syncDir: c.int) -> c.int,
	xAccess:           proc "c" (vfs: ^VFS, zName: cstring, flags: Access_Mode, pResOut: ^c.int) -> c.int,
	xFullPathname:     proc "c" (vfs: ^VFS, zName: cstring, nOut: c.int, zOut: [^]c.char) -> c.int,
	xDlOpen:           proc "c" (vfs: ^VFS, zFilename: cstring) -> rawptr,
	xDlError:          proc "c" (vfs: ^VFS, nByte: c.int, zErrMsg: [^]c.char),
	xDlSym:            proc "c" (vfs: ^VFS, handle: rawptr, zSymbol: cstring) -> proc "c" (),
	xDlClose:          proc "c" (vfs: ^VFS, handle: rawptr),
	xRandomness:       proc "c" (vfs: ^VFS, nByte: c.int, zOut: [^]c.char) -> c.int,
	xSleep:            proc "c" (vfs: ^VFS, microseconds: c.int) -> c.int,
	xCurrentTime:      proc "c" (vfs: ^VFS, prNow: ^f64) -> c.int,
	xGetLastError:     proc "c" (vfs: ^VFS, nByte: c.int, zErrMsg: [^]c.char) -> c.int,
	xCurrentTimeInt64: proc "c" (vfs: ^VFS, piNow: ^Int64) -> c.int,
	xSetSystemCall:    proc "c" (vfs: ^VFS, zName: cstring, newFunc: Syscall_Ptr) -> c.int,
	xGetSystemCall:    proc "c" (vfs: ^VFS, zName: cstring) -> Syscall_Ptr,
	xNextSystemCall:   proc "c" (vfs: ^VFS, zName: cstring) -> cstring,
}

Mem_Methods :: struct {
	xMalloc:   proc "c" (size: c.int) -> rawptr,
	xFree:     proc "c" (ptr: rawptr),
	xRealloc:  proc "c" (ptr: rawptr, size: c.int) -> rawptr,
	xSize:     proc "c" (ptr: rawptr) -> c.int,
	xRoundup:  proc "c" (size: c.int) -> c.int,
	xInit:     proc "c" (arg: rawptr) -> c.int,
	xShutdown: proc "c" (arg: rawptr),
	pAppData:  rawptr,
}

Mutex_Methods :: struct {
	xMutexInit:    proc "c" () -> c.int,
	xMutexEnd:     proc "c" () -> c.int,
	xMutexAlloc:   proc "c" (id: Mutex_Type) -> ^Mutex,
	xMutexFree:    proc "c" (m: ^Mutex),
	xMutexEnter:   proc "c" (m: ^Mutex),
	xMutexTry:     proc "c" (m: ^Mutex) -> c.int,
	xMutexLeave:   proc "c" (m: ^Mutex),
	xMutexHeld:    proc "c" (m: ^Mutex) -> c.int,
	xMutexNotheld: proc "c" (m: ^Mutex) -> c.int,
}

PCache_Page :: struct {
	pBuf:   rawptr,
	pExtra: rawptr,
}

PCache_Methods2 :: struct {
	iVersion:   c.int,
	pArg:       rawptr,
	xInit:      proc "c" (arg: rawptr) -> c.int,
	xShutdown:  proc "c" (arg: rawptr),
	xCreate:    proc "c" (szPage: c.int, szExtra: c.int, bPurgeable: c.int) -> ^PCache,
	xCachesize: proc "c" (p: ^PCache, nCachesize: c.int),
	xPagecount: proc "c" (p: ^PCache) -> c.int,
	xFetch:     proc "c" (p: ^PCache, key: c.uint, createFlag: c.int) -> ^PCache_Page,
	xUnpin:     proc "c" (p: ^PCache, page: ^PCache_Page, discard: c.int),
	xRekey:     proc "c" (p: ^PCache, page: ^PCache_Page, oldKey: c.uint, newKey: c.uint),
	xTruncate:  proc "c" (p: ^PCache, iLimit: c.uint),
	xDestroy:   proc "c" (p: ^PCache),
	xShrink:    proc "c" (p: ^PCache),
}

VTab :: struct {
	pModule: ^Module,
	nRef:    c.int,
	zErrMsg: [^]c.char,
}

VTab_Cursor :: struct {
	pVtab: ^VTab,
}

Index_Constraint :: struct {
	iColumn:     c.int,
	op:          Index_Constraint_Op,
	usable:      c.uchar,
	iTermOffset: c.int,
}

Index_Orderby :: struct {
	iColumn: c.int,
	desc:    c.uchar,
}

Index_Constraint_Usage :: struct {
	argvIndex: c.int,
	omit:      c.uchar,
}

Index_Info :: struct {
	nConstraint:      c.int,
	aConstraint:      [^]Index_Constraint,
	nOrderBy:         c.int,
	aOrderBy:         [^]Index_Orderby,
	aConstraintUsage: [^]Index_Constraint_Usage,
	idxNum:           c.int,
	idxStr:           [^]c.char,
	needToFreeIdxStr: c.int,
	orderByConsumed:  c.int,
	estimatedCost:    f64,
	estimatedRows:    Int64,
	idxFlags:         Index_Scan_Flags,
	colUsed:          UInt64,
}

Module :: struct {
	iVersion:      c.int,
	xCreate:       proc "c" (db: ^Sqlite3, pAux: rawptr, argc: c.int, argv: [^]cstring, ppVTab: ^^VTab, pzErr: ^[^]c.char) -> c.int,
	xConnect:      proc "c" (db: ^Sqlite3, pAux: rawptr, argc: c.int, argv: [^]cstring, ppVTab: ^^VTab, pzErr: ^[^]c.char) -> c.int,
	xBestIndex:    proc "c" (pVTab: ^VTab, info: ^Index_Info) -> c.int,
	xDisconnect:   proc "c" (pVTab: ^VTab) -> c.int,
	xDestroy:      proc "c" (pVTab: ^VTab) -> c.int,
	xOpen:         proc "c" (pVTab: ^VTab, ppCursor: ^^VTab_Cursor) -> c.int,
	xClose:        proc "c" (pCursor: ^VTab_Cursor) -> c.int,
	xFilter:       proc "c" (pCursor: ^VTab_Cursor, idxNum: c.int, idxStr: cstring, argc: c.int, argv: [^]^Value) -> c.int,
	xNext:         proc "c" (pCursor: ^VTab_Cursor) -> c.int,
	xEof:          proc "c" (pCursor: ^VTab_Cursor) -> c.int,
	xColumn:       proc "c" (pCursor: ^VTab_Cursor, ctx: ^Context, col: c.int) -> c.int,
	xRowid:        proc "c" (pCursor: ^VTab_Cursor, pRowid: ^Int64) -> c.int,
	xUpdate:       proc "c" (pVTab: ^VTab, argc: c.int, argv: [^]^Value, pRowid: ^Int64) -> c.int,
	xBegin:        proc "c" (pVTab: ^VTab) -> c.int,
	xSync:         proc "c" (pVTab: ^VTab) -> c.int,
	xCommit:       proc "c" (pVTab: ^VTab) -> c.int,
	xRollback:     proc "c" (pVTab: ^VTab) -> c.int,
	xFindFunction: proc "c" (pVTab: ^VTab, nArg: c.int, zName: cstring, pxFunc: ^Func_Proc, ppArg: ^rawptr) -> c.int,
	xRename:       proc "c" (pVTab: ^VTab, zNew: cstring) -> c.int,
	xSavepoint:    proc "c" (pVTab: ^VTab, level: c.int) -> c.int,
	xRelease:      proc "c" (pVTab: ^VTab, level: c.int) -> c.int,
	xRollbackTo:   proc "c" (pVTab: ^VTab, level: c.int) -> c.int,
	xShadowName:   proc "c" (zName: cstring) -> c.int,
	xIntegrity:    proc "c" (pVTab: ^VTab, zSchema: cstring, zTabName: cstring, mFlags: c.int, pzErr: ^[^]c.char) -> c.int,
}

RTree_Geometry :: struct {
	pContext: rawptr,
	nParam:   c.int,
	aParam:   [^]RTree_Dbl,
	pUser:    rawptr,
	xDelUser: Destructor_Proc,
}

RTree_Query_Info :: struct {
	pContext:      rawptr,
	nParam:        c.int,
	aParam:        [^]RTree_Dbl,
	pUser:         rawptr,
	xDelUser:      Destructor_Proc,
	aCoord:        [^]RTree_Dbl,
	anQueue:       [^]c.uint,
	nCoord:        c.int,
	iLevel:        c.int,
	mxLevel:       c.int,
	iRowid:        Int64,
	rParentScore:  RTree_Dbl,
	eParentWithin: c.int,
	eWithin:       c.int,
	rScore:        RTree_Dbl,
	apSqlParam:    [^]^Value,
}

Scan_Error :: enum {
	None,
	Not_A_Struct_Or_Scalar,
	Type_Mismatch,
	Unsupported_Type,
	Invalid_Bind_Type,
	Column_Out_Of_Range,
}

Error :: union {
	Result_Code,
	Scan_Error,
	mem.Allocator_Error,
}
