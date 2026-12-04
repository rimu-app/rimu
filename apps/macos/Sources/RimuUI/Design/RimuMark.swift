import SwiftUI

/// The Rimu mark: the crown of a rimu tree as one flat shape in the accent
/// colour (Figma component "Rimu mark", 48 pt box). It is the crown of the
/// app icon (`Packaging/Rimu.icon/Assets/Crown.svg`) without the tile, so it
/// follows the theme.
public struct RimuMark: View {
    /// Edge length in points.
    let size: CGFloat

    /// Edge length of the artboard the crown's path is written in: the
    /// app icon's, of which the mark's 48 pt box is a scaled copy.
    static let artboard: CGFloat = 824

    /// The crown's outline in artboard units, as in the app icon's `Crown.svg`.
    static let crownData: String =
        "M 361 107 C 359 97 367 92 381 94 C 443 102 488 133 520 184 C 542 217 554 254 561 286 "
        + "C 563 296 556 302 550 293 C 535 270 517 250 496 236 C 490 232 484 238 489 244 "
        + "C 504 264 517 286 528 310 C 530 316 533 319 540 321 C 595 337 635 379 652 433 "
        + "C 655 444 647 450 640 441 C 607 405 586 396 553 393 C 546 392 542 399 548 404 "
        + "C 575 425 590 459 594 487 C 596 498 588 501 581 492 C 558 461 533 444 495 436 "
        + "C 486 434 482 442 488 449 C 500 462 510 479 516 495 C 518 502 523 506 531 509 "
        + "C 567 520 591 548 601 586 C 604 599 596 602 589 592 C 564 558 525 550 487 544 "
        + "C 458 539 430 550 423 575 C 410 613 411 658 425 697 C 429 709 425 717 414 717 L 400 717 "
        + "C 391 717 385 711 382 703 C 369 664 368 621 382 575 C 392 544 369 525 335 527 "
        + "C 283 531 239 556 216 590 C 209 600 201 595 203 583 C 211 543 239 509 276 491 "
        + "C 282 488 281 481 274 481 C 230 482 195 505 177 537 C 171 548 163 545 164 533 "
        + "C 168 481 199 437 248 413 C 280 397 317 395 347 401 C 356 403 360 395 354 390 "
        + "C 334 371 300 362 266 366 C 228 370 205 386 183 411 C 176 419 170 414 173 403 "
        + "C 185 358 221 317 262 300 C 290 288 323 285 350 291 C 357 292 361 286 356 281 "
        + "C 339 264 311 257 282 261 C 253 265 233 276 215 295 C 209 302 203 297 207 287 "
        + "C 225 245 251 215 294 199 C 321 189 350 188 376 193 C 384 194 390 187 386 180 "
        + "C 369 153 365 131 361 107 Z "

    /// Create the mark.
    ///
    /// - Parameter size: Edge length in points (56 on the welcome screen, 40 in the reading pane).
    public init(size: CGFloat = 48) {
        self.size = size
    }

    /// The crown in accent/default, scaled to the mark's size.
    public var body: some View {
        Self.crown(size: size)
            .fill(Palette.accent)
            .frame(width: size, height: size, alignment: .topLeading)
            .accessibilityLabel("Rimu")
    }

    /// The crown's outline inside a square box.
    ///
    /// - Parameter size: Edge length of the box in points.
    /// - Returns: The path, placed in the box as the crown sits in the app icon (empty if the data is malformed).
    static func crown(size: CGFloat) -> Path {
        let outline: Path = (try? IconPathParser.parse(crownData, offset: .zero)) ?? Path()
        let scale: CGFloat = size / artboard
        return outline.applying(CGAffineTransform(scaleX: scale, y: scale))
    }
}
