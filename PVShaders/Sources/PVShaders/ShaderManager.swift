//
//  ShaderManager.swift
//  Provenance
//
//  Created by Joseph Mattiello on 7/13/22.
//  Copyright © 2022 Provenance Emu. All rights reserved.
//

import Foundation
import PVLogging
import PVPrimitives
import PVSettings
import Defaults

@objc
public enum ShaderType: UInt, Codable {
    case blitter
    case filter
    case vertex
}

@objc public final class Shader: NSObject, Codable {
    @objc public let type: ShaderType
    @objc public let name: String
    @objc public let function: String

    @objc
    public init(type: ShaderType, name: String, function: String) {
        self.type = type
        self.name = name
        self.function = function
    }
}

public protocol ShaderProvider {
    var shaders: [Shader] { get }
}

@objc
public final class MetalShaderManager: NSObject, ShaderProvider, @unchecked Sendable {

    @objc(sharedInstance)
    public static let shared: MetalShaderManager = MetalShaderManager()

    private let registryLock = NSLock()
    private var categories: [ShaderType: [Shader]] = [:]
    private var registeredShaders: [Shader] = {
        let shaders: [Shader] = [
            .init(type: .vertex, name: "Fullscreen", function: "fullscreen_vs"),
            .init(type: .blitter, name: "Blitter", function: "blit_ps"),
            .init(type: .filter, name: "Complex CRT", function: "crt_filter_ps"),
            .init(type: .filter, name: "Simple CRT", function: "simpleCRT"),
            .init(type: .filter, name: "LCD", function: "lcdFilter"),
            .init(type: .filter, name: "Line Tron", function: "lineTron"),
            .init(type: .filter, name: "Mega Tron", function: "megaTron"),
            .init(type: .filter, name: "ulTron", function: "ultron"),
            .init(type: .filter, name: "Game Boy", function: "gameBoyFilter"),
            .init(type: .filter, name: "VHS", function: "vhsFilter")
        ]
        ILOG("Registered shaders: \(shaders.map { $0.name })")
        return shaders
    }()

    public var shaderBundle: Bundle {
        return Bundle.module
    }

    @objc public var shaders: [Shader] {
        get { registryLock.withLock { registeredShaders } }
        set { registryLock.withLock { registeredShaders = newValue } }
    }

    @objc public var vertexShaders: [Shader] {
        get { shaders(forType: .vertex) }
        set { registryLock.withLock { categories[.vertex] = newValue } }
    }

    @objc public var filterShaders: [Shader] {
        get { shaders(forType: .filter) }
        set { registryLock.withLock { categories[.filter] = newValue } }
    }

    @objc public var blitterShaders: [Shader] {
        get { shaders(forType: .blitter) }
        set { registryLock.withLock { categories[.blitter] = newValue } }
    }

    @objc
    public func filterShader(forName name: String) -> Shader? {
        return filterShaders.first(where: { $0.name == name })
    }

    public func filterShader(forOption option: MetalFilterModeOption, screenType: ScreenTypeObjC) -> Shader? {
        switch option {
        case .none:
            return nil
        case .always(let filter):
            return filterShaders.first(where: { $0.name == filter.description })
        case .auto(let crt, let lcd):
            switch screenType {
            case .colorLCD, .monochromaticLCD:
                return filterShaders.first(where: { $0.name == lcd.description })
            case .dotMatrix:
                return filterShaders.first(where: { $0.name == "Game Boy" })
            case .crt:
                return filterShaders.first(where: { $0.name == crt.description })
            case .modern, .unknown:
                return nil
            }
        }
    }

    @objc
    public func currentFilterShader(for screenType: ScreenTypeObjC) -> Shader? {
        let mode = Defaults[.metalFilterMode]
        return filterShader(forOption: mode, screenType: screenType)
    }

    private func shaders(forType type: ShaderType) -> [Shader] {
        registryLock.withLock {
            if let cached = categories[type] { return cached }
            let filtered = registeredShaders.filter { $0.type == type }
            categories[type] = filtered
            return filtered
        }
    }
}
