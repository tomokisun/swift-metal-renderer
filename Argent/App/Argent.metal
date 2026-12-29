// The app ships both path kernels in its default library. SwiftPM clients load
// the same shader sources from Bundle.module and compile the requested variant.
#include "../Sources/Argent/Shaders/Interface.metal"
#include "../Sources/Argent/Shaders/Stochastic.metal"
#include "../Sources/Argent/Shaders/Pour.metal"
#include "../Sources/Argent/Shaders/Organic.metal"
#include "../Sources/Argent/Shaders/Surfaces.metal"
#include "../Sources/Argent/Shaders/Illumination.metal"
#include "../Sources/Argent/Shaders/Diffusion.metal"
#include "../Sources/Argent/Shaders/Optics.metal"
#include "../Sources/Argent/Shaders/Objective.metal"
#include "../Sources/Argent/Shaders/Vapor.metal"

#define FULL_GLASS 1
#include "../Sources/Argent/Shaders/Integrate.metal"
#undef FULL_GLASS

#define FULL_GLASS 0
#define pathLight pathLightPreview
#define traceCamera traceCameraPreview
#include "../Sources/Argent/Shaders/Integrate.metal"
#undef pathLight
#undef traceCamera
#undef FULL_GLASS

#include "../Sources/Argent/Shaders/Track.metal"
#include "../Sources/Argent/Shaders/Capture.metal"
#include "../Sources/Argent/Shaders/Develop.metal"
