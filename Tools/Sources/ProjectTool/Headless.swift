//
//  Headless.swift
//  ProjectTool
//
//  AIA-0970: build, run and drive the headless ML Browser in the Simulator. Since AIA-1008 the
//  commands are HeadlessKit's `HeadlessTool`; `MLBrowserHeadless` (ProjectToolCore) is ML Browser's.
//

import ArgumentParser
import Foundation
import HeadlessSimulatorLauncher
import ProjectToolCore

/// `ProjectTool headless …` — see `specification/HEADLESS.md`. Every argument goes to the kit
/// verbatim, `--help` included: the kit parses the command line and prints the usage.
struct Headless: AsyncParsableCommand {
	static let configuration = CommandConfiguration(
		commandName: "headless",
		abstract: "Build, run and drive the headless ML Browser (AIA-0970).",
		helpNames: []
	)

	@Argument(parsing: .allUnrecognized, help: "The kit's command line: build, up, exec, down, reset, test or help.")
	var arguments: [String] = []

	func run() async throws {
		let project = MLBrowserHeadless(runTool: { try runShellCommand($0, arguments: $1) }, processList: processList)
		do {
			try await HeadlessTool.run(arguments, project: project)
		} catch {
			if let message = HeadlessTool.message(for: error) {
				FileHandle.standardError.write(Data("Error: \(message)\n".utf8))
			}
			throw ExitCode(HeadlessTool.exitCode(for: error))
		}
	}
}

/// Ask ps only for process identities. A printed command line loses argument boundaries.
@Sendable private func processList() throws -> [[String]] {
	let task = Process()
	task.executableURL = URL(fileURLWithPath: "/bin/ps")
	task.arguments = ["-x", "-o", "pid=,ucomm="]
	let output = Pipe()
	task.standardOutput = output
	task.standardError = FileHandle.nullDevice
	try task.run()
	let data = output.fileHandleForReading.readDataToEndOfFile()
	task.waitUntilExit()
	guard task.terminationStatus == 0, !data.isEmpty else {
		throw ValidationError("Could not list running builds (ps exit \(task.terminationStatus))")
	}
	// One malformed process name must not hide a different, valid xcodebuild entry.
	// swiftlint:disable:next optional_data_string_conversion
	return try String(decoding: data, as: UTF8.self).split(separator: "\n").compactMap { line in
		let fields = line.split(whereSeparator: \.isWhitespace)
		guard fields.count == 2, fields[1] == "xcodebuild", let pid = pid_t(fields[0]) else { return nil }
		var query = [CTL_KERN, KERN_PROCARGS2, pid]
		var size = Int(sysconf(_SC_ARG_MAX))
		guard size > 0 else { throw ValidationError("Could not determine the argument limit") }
		var buffer = Data(count: size)
		let result = buffer.withUnsafeMutableBytes { sysctl(&query, 3, $0.baseAddress, &size, nil, 0) }
		guard result == 0 else {
			if errno == ESRCH { return nil } // The build has already exited.
			throw ValidationError("Could not check the arguments of xcodebuild \(pid)")
		}
		let arguments = try HeadlessBuild.arguments(from: buffer.prefix(size))
		return try HeadlessBuild.resolvingDerivedData(in: arguments) {
			var info = proc_vnodepathinfo()
			let length = Int32(MemoryLayout.size(ofValue: info))
			let count = proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, length)
			guard count == length else {
				if count <= 0 && errno == ESRCH { return nil }
				throw ValidationError("Could not check the working directory of xcodebuild \(pid)")
			}
			let path = withUnsafeBytes(of: &info.pvi_cdir.vip_path) { bytes in
				String(bytes: bytes.prefix { $0 != 0 }, encoding: .utf8)
			}
			guard let path, path.hasPrefix("/") else {
				throw ValidationError("Invalid working directory for xcodebuild \(pid)")
			}
			return URL(fileURLWithPath: path, isDirectory: true)
		}
	}
}
