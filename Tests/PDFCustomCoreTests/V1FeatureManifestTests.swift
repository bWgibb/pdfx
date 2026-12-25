import PDFCustomCore
import Testing

@Test
func v1FeatureManifestCoversTheCommittedMVPRequirements() {
    let ids = Set(V1FeatureManifest.requiredFeatures.map(\.id))

    #expect(ids.contains("open-menu"))
    #expect(ids.contains("drag-drop"))
    #expect(ids.contains("continuous-scroll"))
    #expect(ids.contains("fit-width"))
    #expect(ids.contains("page-navigation"))
    #expect(ids.contains("go-to-page"))
    #expect(ids.contains("search"))
    #expect(ids.contains("thumbnail-sidebar"))
    #expect(ids.contains("outline-sidebar"))
    #expect(ids.contains("spacebar-pan"))
    #expect(ids.contains("trackpad-scroll"))
    #expect(ids.contains("pinch-zoom"))
    #expect(ids.contains("highlight"))
    #expect(ids.contains("text-note"))
    #expect(ids.contains("rectangle"))
    #expect(ids.contains("line"))
    #expect(ids.contains("arrow"))
    #expect(ids.contains("freehand"))
    #expect(ids.contains("save"))
    #expect(ids.contains("save-as"))
    #expect(ids.contains("unsaved-warning"))
    #expect(ids.contains("recent-files"))
    #expect(ids.contains("flatten-export"))
    #expect(ids.contains("self-check"))
    #expect(V1FeatureManifest.requiredFeatures.count >= 25)
}

@Test
func selfCheckReportListsAllRequiredFeatures() {
    let report = V1FeatureManifest.selfCheckReport()

    for feature in V1FeatureManifest.requiredFeatures {
        #expect(report.contains(feature.id))
        #expect(report.contains(feature.title))
    }
}
