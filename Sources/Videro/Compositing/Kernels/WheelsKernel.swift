import CoreImage
import Foundation

/// Lift/Gamma/Gain color wheels via a per-pixel Metal kernel
/// Kernel: `Metal/Wheels.metal`.
enum WheelsKernel {
    private static let kernel = CIKernelLoader.colorKernel("Wheels", "wheels")

    static func apply(_ image: CIImage, params p: ResolvedEffectParams) -> CIImage {
        guard let kernel, !ColorWheels.isNeutral(p.value) else { return image }
        let c = ColorWheels.coefficients(p.value)
        func vec(_ v: [Double]) -> CIVector { CIVector(x: v[0], y: v[1], z: v[2]) }
        return kernel.apply(extent: image.extent,
                            arguments: [image, vec(c.lift), vec(c.gain), vec(c.invGamma)]) ?? image
    }
}
