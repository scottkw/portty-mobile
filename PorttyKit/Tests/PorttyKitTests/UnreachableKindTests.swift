import Testing
@testable import PorttyKit

@Suite("UnreachableKindTests")
struct UnreachableKindTests {
    @Test(arguments: [
        (-1004, nil, nil, UnreachableKind.refused),
        (-1200, 3, -9816, .refused),
        (-1005, 1, 54, .refused),
        (-1005, 1, 61, .refused),
        (-1005, nil, nil, .connectionLost),
        (-1005, 1, 32, .connectionLost),
        (-1200, 3, -9806, .tls),
        (-1200, nil, nil, .tls),
        (-1202, nil, nil, .tls),
        (-1201, nil, nil, .tls),
        (-1206, nil, nil, .tls),
        (-1001, nil, nil, .timeout),
        (-1003, nil, nil, .dns),
        (-1006, nil, nil, .dns),
        (-1009, nil, nil, .offline),
        (-999, nil, nil, .cancelled),
        (-1011, nil, nil, .other(-1011)),
    ] as [(Int, Int?, Int?, UnreachableKind)])
    func classifyTable(code: Int, domain: Int?, streamCode: Int?, expected: UnreachableKind) {
        let shape = NetworkErrorShape(urlErrorCode: code, streamErrorDomain: domain, streamErrorCode: streamCode)
        #expect(UnreachableKind.classify(shape) == expected)
    }
}
