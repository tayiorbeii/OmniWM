// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
@testable import OmniWMCtl
import OmniWMIPC
import XCTest

final class LayoutRecipeIPCContractTests: XCTestCase {
    private enum TestFailure: Error {
        case unexpectedPayload
    }

    func testRecipeRequestsRoundTripAndRequireANameOnlyForApply() throws {
        for (index, request) in [IPCWindowRecipeRequest.list, .apply(name: "Research")].enumerated() {
            let envelope = IPCRequest(id: "recipe-\(index)", windowRecipe: request)
            let decoded = try JSONDecoder().decode(IPCRequest.self, from: JSONEncoder().encode(envelope))
            XCTAssertEqual(decoded, envelope)
            XCTAssertEqual(decoded.kind, .windowRecipe)
            XCTAssertEqual(
                try IPCWire.decodeRequest(from: IPCWire.encodeRequestLine(envelope)),
                envelope
            )
        }
        XCTAssertEqual(IPCRequestKind.windowRecipe.rawValue, "window-recipe")
        XCTAssertEqual(IPCResponseKind(requestKind: .windowRecipe), .windowRecipe)

        let apply = try JSONSerialization.jsonObject(
            with: JSONEncoder().encode(IPCWindowRecipeRequest.apply(name: "Research"))
        ) as? [String: String]
        XCTAssertEqual(apply, ["name": "apply", "recipe": "Research"])
        for invalid in [#"{"name":"apply"}"#, #"{"name":"list","recipe":"x"}"#, #"{"name":"inspect"}"#] {
            XCTAssertThrowsError(try JSONDecoder().decode(IPCWindowRecipeRequest.self, from: Data(invalid.utf8)))
        }
    }

    func testParserHelpAndCompletionsExposeListAndApply() throws {
        let cases: [(arguments: [String], request: IPCWindowRecipeRequest)] = [
            (["window", "recipe", "list"], .list),
            (["window", "recipe", "apply", " Research "], .apply(name: " Research "))
        ]
        for testCase in cases {
            let parsed = try CLIParser.parse(arguments: ["omniwmctl"] + testCase.arguments)
            guard case let .windowRecipe(request) = parsed.request.payload else { throw TestFailure.unexpectedPayload }
            XCTAssertEqual(request, testCase.request)
        }
        for invocation in [
            ["window", "recipe"],
            ["window", "recipe", "apply"],
            ["window", "recipe", "apply", "a", "b"],
            ["window", "recipe", "list", "extra"],
            ["window", "recipe", "save", "Research"]
        ] {
            XCTAssertThrowsError(try CLIParser.parse(arguments: ["omniwmctl"] + invocation)) { error in
                XCTAssertEqual(error as? CLIParseError, .usage(CLIParser.usageText))
            }
        }

        XCTAssertEqual(
            IPCAutomationManifest.windowRecipeActionDescriptors.map(\.path),
            ["window recipe list [--json]", "window recipe apply <name>"]
        )
        for path in IPCAutomationManifest.windowRecipeActionDescriptors.map(\.path) {
            XCTAssertTrue(CLIParser.usageText.contains("omniwmctl \(path)"))
        }
        XCTAssertTrue(CLICompletionCatalog.windowActionNames.contains("recipe"))
        XCTAssertEqual(CLICompletionSelector.suggestions(words: ["omniwmctl", "window", "rec"]), ["recipe"])
        XCTAssertEqual(
            CLICompletionSelector.suggestions(words: ["omniwmctl", "window", "recipe", ""]),
            ["apply", "list"]
        )
    }

    func testApplyResultRoundTripsAndRendersWindowsAndSteps() throws {
        let workspace = IPCWorkspaceRef(id: "workspace-1", rawName: "1", displayName: "Code", number: 1)
        let result = IPCWindowRecipeApplyResult(
            recipe: "Research",
            group: "Browsers",
            action: .gatherColumn,
            outcome: .partial,
            reason: .stepFailed,
            failedStep: .tabbed,
            groupStatus: .resolved,
            workspace: workspace,
            windows: [
                IPCWindowRecipeWindowResult(windowId: "window-a", status: .moved),
                IPCWindowRecipeWindowResult(windowId: "window-b", status: .unchanged)
            ],
            steps: [
                IPCWindowRecipeStepResult(step: .gather, status: .applied),
                IPCWindowRecipeStepResult(step: .tabbed, status: .failed),
                IPCWindowRecipeStepResult(step: .focus, status: .skipped)
            ]
        )
        let response = IPCResponse.failure(
            id: "apply",
            kind: .windowRecipe,
            code: .recipeStepFailed,
            result: IPCResult(windowRecipeApply: result)
        )
        let decoded = try IPCWire.decodeResponse(from: IPCWire.encodeResponseLine(response))
        XCTAssertEqual(decoded, response)
        XCTAssertEqual(decoded.result?.kind, .windowRecipeApply)
        XCTAssertEqual(CLIRenderer.exitCode(for: decoded), .rejected)

        let text = try String(decoding: CLIRenderer.responseOutput(decoded, format: .table).data, as: UTF8.self)
        for expected in [
            "recipe_step_failed",
            "recipe Research (gather-column Browsers): partial (step-failed), failed step: tabbed on Code",
            "window-a",
            "moved",
            "tabbed",
            "failed",
            "skipped"
        ] {
            XCTAssertTrue(text.contains(expected), "missing \(expected) in\n\(text)")
        }
    }

    func testRecipeListRendersOptionsFocusAndIssues() throws {
        let recipes = IPCWindowRecipesResult(recipes: [
            IPCWindowRecipeDefinition(
                id: "a",
                name: "Research",
                group: "Browsers",
                action: .gatherColumn,
                columnWidth: 0.5,
                tabbed: true,
                focus: .mark,
                focusMark: "docs"
            ),
            IPCWindowRecipeDefinition(
                id: "b",
                name: "Chat",
                group: "Missing",
                action: .summon,
                focus: .keep,
                issues: [IPCWindowRecipeIssue(code: .unknownGroup), .init(code: .unsupportedOption, option: .tabbed)]
            )
        ])
        let response = IPCResponse.success(id: "list", kind: .windowRecipe, result: IPCResult(windowRecipes: recipes))
        XCTAssertEqual(try IPCWire.decodeResponse(from: IPCWire.encodeResponseLine(response)), response)
        let text = try String(decoding: CLIRenderer.responseOutput(response, format: .table).data, as: UTF8.self)
        for expected in [
            "Research", "gather-column", "width 0.5, tabbed", "mark docs", "valid",
            "Chat", "summon", "keep", "unknown-group, unsupported-option tabbed"
        ] {
            XCTAssertTrue(text.contains(expected), "missing \(expected) in\n\(text)")
        }
        let empty = IPCResponse.success(
            id: "list",
            kind: .windowRecipe,
            result: IPCResult(windowRecipes: IPCWindowRecipesResult(recipes: []))
        )
        let emptyText = try String(decoding: CLIRenderer.responseOutput(empty, format: .text).data, as: UTF8.self)
        XCTAssertTrue(emptyText.contains("no layout recipes"))
    }

    func testTypedRecipeCodesAreStableOnTheWire() {
        XCTAssertEqual(IPCErrorCode.invalidRecipeName.rawValue, "invalid_recipe_name")
        XCTAssertEqual(IPCErrorCode.unknownRecipe.rawValue, "unknown_recipe")
        XCTAssertEqual(IPCErrorCode.invalidRecipe.rawValue, "invalid_recipe")
        XCTAssertEqual(IPCErrorCode.groupNoMatch.rawValue, "group_no_match")
        XCTAssertEqual(IPCErrorCode.groupIncomplete.rawValue, "group_incomplete")
        XCTAssertEqual(IPCErrorCode.focusUnresolved.rawValue, "focus_unresolved")
        XCTAssertEqual(IPCErrorCode.recipeStepFailed.rawValue, "recipe_step_failed")
        XCTAssertEqual(IPCResultKind.windowRecipes.rawValue, "window-recipes")
        XCTAssertEqual(IPCResultKind.windowRecipe.rawValue, "window-recipe")
        XCTAssertEqual(IPCResultKind.windowRecipeApply.rawValue, "window-recipe-apply")
        XCTAssertEqual(IPCWindowRecipeAction.gatherColumn.rawValue, "gather-column")
        XCTAssertEqual(IPCWindowRecipeFocus.firstMember.rawValue, "first-member")
        XCTAssertEqual(IPCWindowRecipeStep.columnWidth.rawValue, "column-width")
    }
}
