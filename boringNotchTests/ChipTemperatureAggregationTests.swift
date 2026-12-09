//
//  ChipTemperatureAggregationTests.swift
//  boringNotchTests
//
//  SPDX-License-Identifier: GPL-3.0-only
//

import XCTest
@testable import boringNotch

final class ChipTemperatureAggregationTests: XCTestCase {
    func testPMUDieSensorsAreRecognized() {
        for name in ["PMU tdie1", "PMU tdie8", "PMU2 tdie4"] {
            XCTAssertTrue(ChipTemperatureAggregation.isDieSensor(name), name)
        }
    }

    func testOtherSensorsAreIgnored() {
        // Names as reported on an M2.
        for name in ["PMU tdev2", "PMU tcal", "PMU2 tcal", "NAND CH0 temp", "gas gauge battery"] {
            XCTAssertFalse(ChipTemperatureAggregation.isDieSensor(name), name)
        }
    }

    func testSummarizeAveragesAndFindsHottest() {
        XCTAssertEqual(
            ChipTemperatureAggregation.summarize([40, 50, 60]),
            ChipTemperature(average: 50, hottest: 60)
        )
    }

    func testSummarizeDropsImplausibleValues() {
        // Some M2 sensors report -1.7 °C; junk and NaN must not skew the result.
        XCTAssertEqual(
            ChipTemperatureAggregation.summarize([-1.7, 0, 45, 55, 400, .nan, .infinity]),
            ChipTemperature(average: 50, hottest: 55)
        )
    }

    func testSummarizeReturnsNilWhenNothingIsPlausible() {
        XCTAssertNil(ChipTemperatureAggregation.summarize([]))
        XCTAssertNil(ChipTemperatureAggregation.summarize([-1.6, .nan]))
    }
}
