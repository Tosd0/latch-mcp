// 画 Connect 图标：一个圆圈加一道横线。用法：swift icon.swift <输出目录>
import AppKit

let out = URL(fileURLWithPath: CommandLine.arguments[1])

func color(_ hex: UInt32) -> CGColor {
  CGColor(srgbRed: CGFloat(hex >> 16 & 0xff) / 255, green: CGFloat(hex >> 8 & 0xff) / 255,
          blue: CGFloat(hex & 0xff) / 255, alpha: 1)
}

/// 在 rect 里画图标内容：米白底，一个圆圈，圈里一道横线。
/// style 用来出几个对比稿：0 浅底深线，1 深底浅线，2 圆圈和横线并排。
func drawIcon(_ ctx: CGContext, in rect: CGRect, style: Int = 0) {
  let s = rect.width / 1024
  let (bg, fg) = style == 1 ? (color(0x1F1F1F), color(0xF5F3EE)) : (color(0xF5F3EE), color(0x1F1F1F))
  ctx.setFillColor(bg)
  ctx.fill(rect)
  ctx.setStrokeColor(fg)
  ctx.setLineWidth(56 * s)
  ctx.setLineCap(.round)
  let mid = CGPoint(x: rect.midX, y: rect.midY)
  if style == 2 {
    ctx.strokeEllipse(in: CGRect(x: mid.x - 270 * s, y: mid.y - 130 * s, width: 260 * s, height: 260 * s))
    ctx.move(to: CGPoint(x: mid.x + 90 * s, y: mid.y))
    ctx.addLine(to: CGPoint(x: mid.x + 270 * s, y: mid.y))
  } else {
    ctx.strokeEllipse(in: CGRect(x: mid.x - 300 * s, y: mid.y - 300 * s, width: 600 * s, height: 600 * s))
    ctx.move(to: CGPoint(x: mid.x - 150 * s, y: mid.y))
    ctx.addLine(to: CGPoint(x: mid.x + 150 * s, y: mid.y))
  }
  ctx.strokePath()
}

func render(_ name: String, _ draw: (CGContext) -> Void) {
  let ctx = CGContext(data: nil, width: 1024, height: 1024, bitsPerComponent: 8, bytesPerRow: 0,
                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
  draw(ctx)
  let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
  try! rep.representation(using: .png, properties: [:])!.write(to: out.appendingPathComponent(name))
}

// 对比稿：三种 style 的满幅方形
for style in 0...2 {
  render("style\(style).png") { drawIcon($0, in: CGRect(x: 0, y: 0, width: 1024, height: 1024), style: style) }
}

// iOS：满幅方形，圆角由系统裁；不能带透明
render("ios.png") { drawIcon($0, in: CGRect(x: 0, y: 0, width: 1024, height: 1024)) }

// macOS：按系统图标网格，824 见方的圆角矩形居中，带一点投影
render("mac.png") { ctx in
  let r = CGRect(x: 100, y: 100, width: 824, height: 824)
  let shape = CGPath(roundedRect: r, cornerWidth: 185, cornerHeight: 185, transform: nil)
  ctx.saveGState()
  ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: CGColor(gray: 0, alpha: 0.3))
  ctx.addPath(shape)
  ctx.setFillColor(.white)
  ctx.fillPath()
  ctx.restoreGState()
  ctx.addPath(shape)
  ctx.clip()
  drawIcon(ctx, in: r)
}
