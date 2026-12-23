import UIKit

struct PlanXform {
    var scale: CGFloat = 1, ox: CGFloat = 0, oy: CGFloat = 0
    var minX: Float = 0, minY: Float = 0
    init(_ a: Analysis, size: CGSize, margin: CGFloat) {
        let b = a.bounds()
        minX = b.minX; minY = b.minY
        let minSpan: Float = a.isObject ? 0.05 : 0.5
        let w = CGFloat(max(b.maxX - b.minX, minSpan)), h = CGFloat(max(b.maxY - b.minY, minSpan))
        scale = min((size.width - margin * 2) / w, (size.height - margin * 2) / h)
        ox = (size.width - w * scale) / 2
        oy = (size.height - h * scale) / 2
    }
    func pt(_ x: Float, _ y: Float) -> CGPoint {
        CGPoint(x: ox + CGFloat(x - minX) * scale, y: oy + CGFloat(y - minY) * scale)
    }
    func inv(_ p: CGPoint) -> (Float, Float) {
        (Float((p.x - ox) / scale) + minX, Float((p.y - oy) / scale) + minY)
    }
}

enum PlanRenderer {
    static func image(_ a: Analysis, size: CGSize = CGSize(width: 1000, height: 1000)) -> UIImage {
        let f = UIGraphicsImageRendererFormat(); f.scale = 1
        return UIGraphicsImageRenderer(size: size, format: f).image { c in draw(a, c.cgContext, size) }
    }

    static func label(_ s: String, at p: CGPoint, size: CGFloat, color: UIColor) {
        let attrs: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: size, weight: .medium), .foregroundColor: color]
        let st = NSAttributedString(string: s, attributes: attrs)
        let sz = st.size()
        st.draw(at: CGPoint(x: p.x - sz.width / 2, y: p.y - sz.height / 2))
    }

    static func draw(_ a: Analysis, _ g: CGContext, _ size: CGSize) {
        let k = size.width / 1000
        UIColor.white.setFill(); g.fill(CGRect(origin: .zero, size: size))
        let tf = PlanXform(a, size: size, margin: 90 * k)
        let wallW = a.isObject ? 4 * k : max(6 * k, 0.12 * tf.scale)

        for o in a.objects {
            let p1 = tf.pt(o.cx - o.w / 2, o.cy - o.d / 2), p2 = tf.pt(o.cx + o.w / 2, o.cy + o.d / 2)
            let r = CGRect(x: p1.x, y: p1.y, width: p2.x - p1.x, height: p2.y - p1.y)
            UIColor(white: 0.88, alpha: 1).setFill(); g.fill(r)
            g.setStrokeColor(UIColor.gray.cgColor); g.setLineWidth(2 * k); g.stroke(r)
            label(o.kind, at: CGPoint(x: r.midX, y: r.midY), size: 18 * k, color: .darkGray)
        }
        func seg(_ s: Seg, _ color: UIColor, _ width: CGFloat) {
            g.setStrokeColor(color.cgColor); g.setLineWidth(width); g.setLineCap(.butt)
            g.move(to: tf.pt(s.x1, s.y1)); g.addLine(to: tf.pt(s.x2, s.y2)); g.strokePath()
        }
        for s in a.walls { seg(s, .black, wallW) }
        for s in a.windows { seg(s, .systemBlue, wallW * 0.7) }
        for s in a.doors { seg(s, .systemOrange, wallW * 0.9) }

        let b = a.bounds()
        let c = tf.pt((b.minX + b.maxX) / 2, (b.minY + b.maxY) / 2)
        for s in a.walls {
            let m = tf.pt((s.x1 + s.x2) / 2, (s.y1 + s.y2) / 2)
            var dx = m.x - c.x, dy = m.y - c.y
            let l = max(0.001, hypot(dx, dy)); dx /= l; dy /= l
            label(Units.len(s.length), at: CGPoint(x: m.x + dx * 30 * k, y: m.y + dy * 30 * k), size: 22 * k, color: .black)
        }
        // Gösterge
        let items: [(String, UIColor)] = a.isObject ? [] : [("Duvar", .black), ("Kapı", .systemOrange), ("Pencere", .systemBlue), ("Nesne", .gray)]
        var x = 30 * k
        let y = size.height - 34 * k
        for (name, col) in items {
            col.setFill(); g.fill(CGRect(x: x, y: y - 8 * k, width: 16 * k, height: 16 * k))
            label(name, at: CGPoint(x: x + 24 * k + 30 * k, y: y), size: 18 * k, color: .darkGray)
            x += 130 * k
        }
    }
}
