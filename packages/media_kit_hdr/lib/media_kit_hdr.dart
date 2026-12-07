/// HDR video output for media_kit: mpv gpu-next surfaces on macOS, iOS,
/// Windows and Linux (Wayland).
library;

export 'src/attach_options.dart' show HdrVideoFit, defaultHdrAttachOptions;
export 'src/controller.dart' show HdrAttachResult, HdrVideoController;
export 'src/eligibility.dart'
    show HdrEligibility, HdrIneligibleReason, hdrSurfaceEligibility;
export 'src/surface_platform.dart'
    show HdrAppliedTarget, HdrDisplayInfo, HdrOutputStart;
