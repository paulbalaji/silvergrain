import GrainZig

package enum EditGroup: String, CaseIterable, Sendable {
    // Raw values are persisted in named subsets, independent of display labels.
    case profile, whiteBalance, exposure, contrast, highlights, shadows, whites, blacks
    case texture, clarity, dehaze, vibrance, saturation, parametricCurve, pointCurve
    case mixer, grayMixer, grading, calibration, sharpening, luminanceNoise, colorNoise
    case lensProfile, distortion, lensVignette, transform, vignette, grain, crop

    package var title: String {
        switch self {
        case .profile: "Profile"
        case .whiteBalance: "White Balance"
        case .exposure: "Exposure"
        case .contrast: "Contrast"
        case .highlights: "Highlights"
        case .shadows: "Shadows"
        case .whites: "Whites"
        case .blacks: "Blacks"
        case .texture: "Texture"
        case .clarity: "Clarity"
        case .dehaze: "Dehaze"
        case .vibrance: "Vibrance"
        case .saturation: "Saturation"
        case .parametricCurve: "Parametric Curve"
        case .pointCurve: "Point Curve"
        case .mixer: "Colour Mixer"
        case .grayMixer: "B&W Mix"
        case .grading: "Colour Grading"
        case .calibration: "Calibration"
        case .sharpening: "Sharpening"
        case .luminanceNoise: "Luminance Noise"
        case .colorNoise: "Colour Noise"
        case .lensProfile: "Lens Profile"
        case .distortion: "Distortion"
        case .lensVignette: "Lens Vignetting"
        case .transform: "Transform"
        case .vignette: "Post-Crop Vignette"
        case .grain: "Grain"
        case .crop: "Crop & Rotation"
        }
    }

    package static let standard: Set<EditGroup> = {
        let groups = sg_standard_edit_groups()
        return Set(allCases.filter {
            switch $0 {
            case .profile: groups.profile
            case .whiteBalance: groups.white_balance
            case .exposure, .contrast, .highlights, .shadows, .whites, .blacks: groups.tone
            case .texture, .clarity, .dehaze, .vibrance, .saturation: groups.presence
            case .parametricCurve, .pointCurve: groups.curves
            case .mixer, .grayMixer: groups.mixer
            case .grading: groups.grading
            case .calibration: groups.calibration
            case .sharpening, .luminanceNoise, .colorNoise: groups.detail
            case .lensProfile, .distortion, .lensVignette: groups.lens
            case .transform: groups.transform
            case .vignette, .grain: groups.effects
            case .crop: groups.crop
            }
        })
    }()
}

extension Edits {
    package var modifiedGroups: Set<EditGroup> {
        // Imported presets can store explicit zeros in otherwise neutral settings.
        var source = self
        if tint == 0 { source.tint = nil }
        if vibrance == 0 { source.vibrance = nil }
        if var channels = colour {
            channels.mixer = channels.mixer.filter { $0.value != ColourControl() }
            if channels.grayMixer?.values.allSatisfy({ $0 == 0 }) == true { channels.grayMixer = nil }
            channels.grading = channels.grading.filter { $0.value != ColourControl() }
            channels.primaries = channels.primaries.filter { $0.value != ColourControl() }
            source.colour = channels
        }
        return Set(EditGroup.allCases.filter { group in
            var isolated = Edits()
            isolated.apply(source, groups: [group])
            return isolated != Edits()
        })
    }

    // A checked group replaces its controls, including resets to neutral.
    package mutating func apply(_ source: Edits, groups: Set<EditGroup>) {
        if groups.count == EditGroup.allCases.count {
            self = source
            return
        }

        let sourceBasic = source.basic ?? BasicEdits()
        var sliders = basic ?? BasicEdits()
        let sourceCurves = source.curves ?? CurveEdits()
        var curvesToApply = curves ?? CurveEdits()
        let sourceColour = source.colour ?? ColourEdits()
        var channels = colour ?? ColourEdits()
        let sourceFinish = source.finishing ?? FinishingEdits()
        var adjustments = finishing ?? FinishingEdits()
        for group in groups {
            switch group {
            case .profile: sliders.profile = sourceBasic.profile
            case .whiteBalance:
                warmth = source.warmth
                tint = source.tint
            case .exposure: exposure = source.exposure
            case .contrast: contrast = source.contrast
            case .highlights: sliders.highlights = sourceBasic.highlights
            case .shadows: sliders.shadows = sourceBasic.shadows
            case .whites: sliders.whites = sourceBasic.whites
            case .blacks: sliders.blacks = sourceBasic.blacks
            case .texture: sliders.texture = sourceBasic.texture
            case .clarity: sliders.clarity = sourceBasic.clarity
            case .dehaze: sliders.dehaze = sourceBasic.dehaze
            case .vibrance: vibrance = source.vibrance
            case .saturation: saturation = source.saturation
            case .parametricCurve:
                curvesToApply.shadows = sourceCurves.shadows
                curvesToApply.darks = sourceCurves.darks
                curvesToApply.lights = sourceCurves.lights
                curvesToApply.highlights = sourceCurves.highlights
                curvesToApply.shadowSplit = sourceCurves.shadowSplit
                curvesToApply.midtoneSplit = sourceCurves.midtoneSplit
                curvesToApply.highlightSplit = sourceCurves.highlightSplit
            case .pointCurve:
                curvesToApply.composite = sourceCurves.composite
                curvesToApply.red = sourceCurves.red
                curvesToApply.green = sourceCurves.green
                curvesToApply.blue = sourceCurves.blue
            case .mixer: channels.mixer = sourceColour.mixer
            case .grayMixer: channels.grayMixer = sourceColour.grayMixer
            case .grading:
                channels.grading = sourceColour.grading
                channels.blending = sourceColour.blending
                channels.balance = sourceColour.balance
            case .calibration:
                channels.primaries = sourceColour.primaries
                channels.shadowTint = sourceColour.shadowTint
            case .sharpening:
                adjustments.sharpen = sourceFinish.sharpen
                adjustments.disableRawSharpening = sourceFinish.disableRawSharpening
                adjustments.radius = sourceFinish.radius
                adjustments.detail = sourceFinish.detail
                adjustments.masking = sourceFinish.masking
            case .luminanceNoise:
                adjustments.luminance = sourceFinish.luminance
                adjustments.disableRawLuminanceNoiseReduction = sourceFinish.disableRawLuminanceNoiseReduction
                adjustments.lumaDetail = sourceFinish.lumaDetail
                adjustments.lumaContrast = sourceFinish.lumaContrast
            case .colorNoise:
                adjustments.chroma = sourceFinish.chroma
                adjustments.disableRawColorNoiseReduction = sourceFinish.disableRawColorNoiseReduction
                adjustments.chromaDetail = sourceFinish.chromaDetail
                adjustments.smoothness = sourceFinish.smoothness
            case .lensProfile:
                lens = source.lens
            case .distortion:
                adjustments.distortion = sourceFinish.distortion
            case .lensVignette:
                adjustments.lensAmount = sourceFinish.lensAmount
                adjustments.lensMidpoint = sourceFinish.lensMidpoint
            case .transform:
                adjustments.vertical = sourceFinish.vertical
                adjustments.horizontal = sourceFinish.horizontal
                adjustments.rotation = sourceFinish.rotation
                adjustments.aspect = sourceFinish.aspect
                adjustments.scale = sourceFinish.scale
                adjustments.offsetX = sourceFinish.offsetX
                adjustments.offsetY = sourceFinish.offsetY
            case .vignette:
                adjustments.amount = sourceFinish.amount
                adjustments.midpoint = sourceFinish.midpoint
                adjustments.roundness = sourceFinish.roundness
                adjustments.feather = sourceFinish.feather
                adjustments.highlights = sourceFinish.highlights
            case .grain:
                adjustments.grain = sourceFinish.grain
                adjustments.size = sourceFinish.size
                adjustments.roughness = sourceFinish.roughness
            case .crop:
                crop = source.crop
                framing = source.framing
                centerX = source.centerX
                centerY = source.centerY
                turns = source.turns
            }
        }

        // Keep explicit neutral records intact when the corresponding values did not change.
        if sliders != (basic ?? BasicEdits()) { basic = sliders == BasicEdits() ? nil : sliders }
        if curvesToApply != (curves ?? CurveEdits()) { curves = curvesToApply == CurveEdits() ? nil : curvesToApply }
        if channels != (colour ?? ColourEdits()) { colour = channels == ColourEdits() ? nil : channels }
        if adjustments != (finishing ?? FinishingEdits()) { finishing = adjustments == FinishingEdits() ? nil : adjustments }
    }
}

// Auto Sync copies the active frame's changed controls, keeping each other frame's
// independent settings. A point curve is one control per channel.
extension Edits {
    package mutating func sync(from previous: Edits, to current: Edits) {
        copyChanges(&self, previous, current, [\.exposure, \.contrast, \.saturation, \.warmth])
        copyChanges(&self, previous, current, [\.tint, \.vibrance])
        if previous.framing != current.framing || previous.crop != current.crop {
            framing = current.framing
            crop = current.crop
        }
        // An imported rectangle has its own centre and straightening angle.
        // Panning a preset alone must never remove that rectangle.
        if framing == nil {
            copyChanges(&self, previous, current, [\.centerX, \.centerY])
        }
        copyChanges(&self, previous, current, [\.turns])
        copyChanges(&self, previous, current, [\.lens])

        if previous.basic != current.basic {
            let old = previous.basic ?? BasicEdits(), new = current.basic ?? BasicEdits()
            var target = basic ?? BasicEdits()
            copyChanges(&target, old, new, [\.highlights, \.shadows, \.whites, \.blacks, \.texture, \.clarity, \.dehaze])
            copyChanges(&target, old, new, [\.profile])
            basic = target == BasicEdits() ? nil : target
        }
        if previous.curves != current.curves {
            let old = previous.curves ?? CurveEdits(), new = current.curves ?? CurveEdits()
            var target = curves ?? CurveEdits()
            copyChanges(&target, old, new, [\.shadows, \.darks, \.lights, \.highlights,
                                            \.shadowSplit, \.midtoneSplit, \.highlightSplit])
            copyChanges(&target, old, new, [\.composite, \.red, \.green, \.blue])
            curves = target == CurveEdits() ? nil : target
        }
        if previous.colour != current.colour {
            let old = previous.colour ?? ColourEdits(), new = current.colour ?? ColourEdits()
            var target = colour ?? ColourEdits()
            copyChanges(&target, old, new, [\.blending, \.balance, \.shadowTint])
            syncChannels(&target.mixer, old.mixer, new.mixer)
            for name in ColourEdits.names {
                let value = new.grayMixer?[name] ?? 0
                if value != (old.grayMixer?[name] ?? 0) { target.setGrayMixer(name, value: value) }
            }
            syncChannels(&target.grading, old.grading, new.grading)
            syncChannels(&target.primaries, old.primaries, new.primaries)
            colour = target == ColourEdits() ? nil : target
        }
        if previous.finishing != current.finishing {
            let old = previous.finishing ?? FinishingEdits(), new = current.finishing ?? FinishingEdits()
            var target = finishing ?? FinishingEdits()
            if old.sharpen != new.sharpen || old.disableRawSharpening != new.disableRawSharpening {
                target.sharpen = new.sharpen
                target.disableRawSharpening = new.disableRawSharpening
            }
            if old.luminance != new.luminance || old.disableRawLuminanceNoiseReduction != new.disableRawLuminanceNoiseReduction {
                target.luminance = new.luminance
                target.disableRawLuminanceNoiseReduction = new.disableRawLuminanceNoiseReduction
            }
            if old.chroma != new.chroma || old.disableRawColorNoiseReduction != new.disableRawColorNoiseReduction {
                target.chroma = new.chroma
                target.disableRawColorNoiseReduction = new.disableRawColorNoiseReduction
            }
            copyChanges(&target, old, new, [
                \.radius, \.detail, \.masking, \.lumaDetail, \.lumaContrast,
                \.chromaDetail, \.smoothness, \.distortion, \.lensAmount, \.lensMidpoint,
                \.vertical, \.horizontal, \.rotation, \.aspect, \.scale, \.offsetX, \.offsetY,
                \.amount, \.midpoint, \.roundness, \.feather, \.highlights, \.grain, \.size, \.roughness
            ])
            finishing = target == FinishingEdits() ? nil : target
        }
    }
}

private func copyChanges<Model, Value: Equatable>(_ target: inout Model, _ previous: Model, _ current: Model,
                                                 _ fields: [WritableKeyPath<Model, Value>]) {
    for field in fields where previous[keyPath: field] != current[keyPath: field] {
        target[keyPath: field] = current[keyPath: field]
    }
}

private func syncChannels(_ target: inout [String: ColourControl], _ previous: [String: ColourControl],
                          _ current: [String: ColourControl]) {
    for name in Set(previous.keys).union(current.keys) {
        let old = previous[name] ?? ColourControl(), new = current[name] ?? ColourControl()
        guard old != new else { continue }
        var value = target[name] ?? ColourControl()
        copyChanges(&value, old, new, [\.hue, \.saturation, \.luminance])
        target[name] = value == ColourControl() ? nil : value
    }
}
