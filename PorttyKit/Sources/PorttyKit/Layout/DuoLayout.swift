import CoreGraphics

/// One reserved region of an iPhone Duo display, converted from the iOS 27.1 framework type by the app's adapter
/// (Portty/Workspace/DuoPostureAdapter.swift). Plain values only, so the posture logic is tested on any host.
public struct DuoRegion: Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        /// The fold.
        case division
        /// A camera cut-out.
        case occlusion
    }

    public var kind: Kind
    /// The frame Apple returns, margins included, in the coordinate space it was read in.
    public var frame: CGRect
    /// Inactive regions still carry a non-empty frame (the margins), so callers must check this flag.
    public var isActive: Bool

    public init(kind: Kind, frame: CGRect, isActive: Bool) {
        self.kind = kind
        self.frame = frame
        self.isActive = isActive
    }
}

public enum DuoSizeClass: String, Sendable, Equatable {
    case compact, regular
}

/// The hinge state the adapter reports. `none` means no hinge was reported (no Duo, or below iOS 27.1).
public enum DuoHingeStatus: String, Sendable, Equatable {
    case none, closed, partiallyOpen, fullyOpen
}
