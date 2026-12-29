import Foundation
import MetalRenderer

let args = Array(CommandLine.arguments.dropFirst())
if args.contains("--help") {
    print("CloudTrainer [--quick] [--validate] [--output /path/CloudWeights.swift]")
} else {
    let quick = args.contains("--quick")
    let validating = args.contains("--validate")
    let renderer = try Renderer(quality: .balanced)
    let sets = try sampleLight(renderer, small: quick, testOnly: validating)
    let train = sets.filter { !$0.validation }.flatMap(\.records)
    let test = sets.filter(\.validation).flatMap(\.records)
    let weights = validating ? nil : fit(train, epochs: quick ? 28 : 100)
    try evaluate(test, renderer: renderer, weights: weights)
    if let index = args.firstIndex(of: "--output"), let weights, index + 1 < args.count {
        try export(weights, to: URL(fileURLWithPath: args[index + 1]))
    }
}
