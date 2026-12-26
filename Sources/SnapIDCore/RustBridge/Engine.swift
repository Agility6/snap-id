import CSnapIDRust

public enum SnapIDEngine {
    public static func checkABI() {
        precondition(sid_abi_version() == SID_ABI_VERSION, "Incompatible SnapID engine. Rebuild with scripts/swift.sh.")
    }
}
