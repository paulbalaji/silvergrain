// Auto Sync copies the active frame's changed controls, keeping each other frame's
// independent settings. A point curve is one control per channel.
extension Edits {
    package mutating func sync(from previous: Edits, to current: Edits) {
        copyChanges(&self, previous, current, [\.exposure, \.contrast, \.saturation, \.warmth, \.centerX, \.centerY])
        copyChanges(&self, previous, current, [\.tint, \.vibrance])
        if previous.framing != current.framing || previous.crop != current.crop ||
            previous.centerX != current.centerX || previous.centerY != current.centerY {
            framing = current.framing
        }
        copyChanges(&self, previous, current, [\.crop])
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
            syncChannels(&target.grading, old.grading, new.grading)
            syncChannels(&target.primaries, old.primaries, new.primaries)
            colour = target == ColourEdits() ? nil : target
        }
        if previous.finishing != current.finishing {
            let old = previous.finishing ?? FinishingEdits(), new = current.finishing ?? FinishingEdits()
            var target = finishing ?? FinishingEdits()
            copyChanges(&target, old, new, [
                \.sharpen, \.radius, \.detail, \.masking, \.luminance, \.lumaDetail, \.lumaContrast,
                \.chroma, \.chromaDetail, \.smoothness, \.distortion, \.lensAmount, \.lensMidpoint,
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
