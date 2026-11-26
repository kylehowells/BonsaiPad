import UIKit
import WebKit

/// Renders SVG as an image, including unsaved source, without rewriting the file.
final class SVGPreviewView: UIView {
	private(set) lazy var webView: WKWebView = {
		let configuration: WKWebViewConfiguration = WKWebViewConfiguration()
		configuration.defaultWebpagePreferences.allowsContentJavaScript = false
		let view: WKWebView = WKWebView(frame: .zero, configuration: configuration)
		view.isOpaque = false
		view.backgroundColor = .clear
		view.scrollView.backgroundColor = .clear
		view.accessibilityLabel = "SVG image preview"
		return view
	}()
	override init(frame: CGRect) {
		super.init(frame: frame)
		self.accessibilityIdentifier = "workspace.svgPreview"
	}
	@available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
	func show(_ source: String) {
		if self.webView.superview == nil { self.addSubview(self.webView) }
		self.webView.frame = self.bounds
		let image: String = Data(source.utf8).base64EncodedString()
		self.webView.loadHTMLString("""
		<!doctype html><html><head><meta name="viewport" content="width=device-width, initial-scale=1">
		<style>html,body{margin:0;width:100%;height:100%;background:transparent}img{display:block;width:100%;height:100%;object-fit:contain}</style>
		</head><body><img alt="SVG image" src="data:image/svg+xml;base64,\(image)"></body></html>
		""", baseURL: nil)
	}
	func clear() {
		guard let view: WKWebView = self.subviews.first as? WKWebView else { return }
		view.stopLoading()
		view.loadHTMLString("", baseURL: nil)
	}
	override func layoutSubviews() {
		super.layoutSubviews()
		self.subviews.first?.frame = self.bounds
	}
}

#if DEBUG
import SwiftUI
#Preview("SVG image") {
	let view: SVGPreviewView = SVGPreviewView()
	view.show("<svg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 160 100'><rect width='160' height='100' rx='16' fill='#78d189'/><text x='80' y='58' text-anchor='middle' font-size='24'>Bonsai</text></svg>")
	return view
}
#endif
