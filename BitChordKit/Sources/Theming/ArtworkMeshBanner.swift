import CoreGraphics

// A cover that fills the player's banner is cropped to it: a square sleeve on a tall, narrow
// screen shows its middle half or so, and the mesh below it is read from all of it. The seam row
// (the colours the banner dissolves into) then comes from the sleeve's outer edges, which the
// screen never showed: a sleeve with dark corners, or a vignette, dissolves into a dark band at the
// sides of the screen under a banner that was bright there. These read the seam row from what the
// banner shows instead, so the cover goes on into the backdrop.

extension ArtworkMesh {
    /// The part of an image of `imageSize` that shows when it fills `frame` (aspect fill, centred),
    /// as a rectangle in the image's own unit coordinates (0…1, y down). The whole image when either
    /// size is empty.
    public static func visibleRect(imageSize: CGSize, frame: CGSize) -> CGRect {
        let whole = CGRect(x: 0, y: 0, width: 1, height: 1)
        guard imageSize.width > 0, imageSize.height > 0, frame.width > 0, frame.height > 0 else { return whole }
        let imageAspect = imageSize.width / imageSize.height
        let frameAspect = frame.width / frame.height
        if frameAspect < imageAspect {
            let width = frameAspect / imageAspect
            return CGRect(x: (1 - width) / 2, y: 0, width: width, height: 1)
        }
        let height = imageAspect / frameAspect
        return CGRect(x: 0, y: (1 - height) / 2, width: 1, height: height)
    }

    /// This mesh with its seam row read from the part of `pixels` that shows in a banner of `frame`
    /// size (the cover filling it): each column's colour is the average of the bottom `1 / rows` of
    /// what shows, across that column's share of it, lifted the same way. Every other row is kept.
    /// This mesh itself when the banner shows the whole cover.
    public func matchingBanner(pixels: ArtworkPixels, frame: CGSize) -> ArtworkMesh {
        let visible = Self.visibleRect(imageSize: CGSize(width: pixels.width, height: pixels.height), frame: frame)
        guard visible.width < 0.999 || visible.height < 0.999,
              pixels.width > 0, pixels.height > 0, columns > 0, rows > 0 else { return self }

        let width = Double(pixels.width)
        let height = Double(pixels.height)
        let bottom = visible.maxY * height
        let top = bottom - visible.height * height / Double(rows)
        let firstY = constrain(Int(top.rounded(.down)), 0, pixels.height - 1)
        let lastY = constrain(Int(bottom.rounded(.up)) - 1, firstY, pixels.height - 1)

        var seam = Array(controlPoints[0..<columns])
        for column in 0..<columns {
            let left = (visible.minX + visible.width * Double(column) / Double(columns)) * width
            let right = (visible.minX + visible.width * Double(column + 1) / Double(columns)) * width
            let firstX = constrain(Int(left.rounded(.down)), 0, pixels.width - 1)
            let lastX = constrain(Int(right.rounded(.up)) - 1, firstX, pixels.width - 1)
            var red = 0, green = 0, blue = 0, count = 0
            for y in firstY...lastY {
                for x in firstX...lastX {
                    let pixel = pixels.pixel(x: x, y: y)
                    red += redOf(pixel)
                    green += greenOf(pixel)
                    blue += blueOf(pixel)
                    count += 1
                }
            }
            guard count > 0 else { continue }
            seam[column] = Self.lifted(opaqueARGB(red: red / count, green: green / count, blue: blue / count))
        }

        var arranged = controlPoints
        for column in 0..<columns { arranged[column] = seam[column] }
        return ArtworkMesh(
            columns: columns,
            rows: rows,
            controlPoints: arranged,
            texture: ArtworkPixels(
                width: Self.textureSize,
                height: Self.textureSize,
                argb: Self.resampled(arranged, cols: columns, rows: rows, size: Self.textureSize)
            )
        )
    }

    init(columns: Int, rows: Int, controlPoints: [UInt32], texture: ArtworkPixels) {
        self.columns = columns
        self.rows = rows
        self.controlPoints = controlPoints
        self.texture = texture
    }
}
