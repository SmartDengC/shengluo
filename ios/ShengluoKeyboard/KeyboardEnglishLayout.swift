import SwiftUI

extension KeyboardRootView {
    var englishKeyboard: some View {
        let lettersRow1 = ["q", "w", "e", "r", "t", "y", "u", "i", "o", "p"]
        let lettersRow2 = ["a", "s", "d", "f", "g", "h", "j", "k", "l"]
        let lettersRow3 = ["z", "x", "c", "v", "b", "n", "m"]
        let numbersRow1 = ["1", "2", "3", "4", "5", "6", "7", "8", "9", "0"]
        let numbersRow2 = ["-", "/", ":", ";", "(", ")", "$", "&", "@", "\""]
        let numbersRow3 = [".", ",", "?", "!", "'", "_"]
        let keyHeight: CGFloat = 34
        let shiftIcon = isShifted ? "shift.fill" : "shift"
        let shiftLabel = isShifted ? "大写" : "切换大小写"

        return VStack(spacing: 6) {
            keyRow(showNumbers ? numbersRow1 : lettersRow1, height: keyHeight)
            keyRow(showNumbers ? numbersRow2 : lettersRow2, height: keyHeight)
                .padding(.horizontal, showNumbers ? 0 : 14)

            HStack(spacing: 5) {
                if !showNumbers {
                    Button(action: handleShiftTap) {
                        Image(systemName: isCapsLocked ? "capslock.fill" : shiftIcon)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle((isShifted || isCapsLocked) ? accent : .primary)
                            .frame(width: 40, height: keyHeight)
                            .background((isShifted || isCapsLocked) ? activeSegmentSurface : secondarySurface, in: RoundedRectangle(cornerRadius: 7))
                            .overlay {
                                RoundedRectangle(cornerRadius: 7).strokeBorder(hairline)
                            }
                    }
                    .buttonStyle(KeyboardPressStyle())
                    .accessibilityLabel(isCapsLocked ? "大写锁定已开启" : shiftLabel)
                }

                keyRow(showNumbers ? numbersRow3 : lettersRow3, height: keyHeight)

                Button(action: onBackspace) {
                    Image(systemName: "delete.left")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(accent)
                        .frame(width: 40, height: keyHeight)
                        .background(secondarySurface, in: RoundedRectangle(cornerRadius: 7))
                        .overlay {
                            RoundedRectangle(cornerRadius: 7).strokeBorder(hairline)
                        }
                }
                .buttonStyle(KeyboardPressStyle())
                .accessibilityLabel("删除")
            }

            HStack(spacing: 6) {
                Button {
                    showNumbers.toggle()
                } label: {
                    Text(showNumbers ? "ABC" : "123")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(accent)
                        .frame(width: 48, height: keyHeight)
                        .background(secondarySurface, in: RoundedRectangle(cornerRadius: 7))
                        .overlay {
                            RoundedRectangle(cornerRadius: 7).strokeBorder(hairline)
                        }
                }
                .buttonStyle(KeyboardPressStyle())
                .accessibilityLabel(showNumbers ? "切换字母" : "切换数字与符号")

                if model.needsInputModeSwitchKey {
                    Button(action: onNextKeyboard) {
                        Image(systemName: "globe")
                            .font(.system(size: 16, weight: .medium))
                            .foregroundStyle(.primary)
                            .frame(width: 40, height: keyHeight)
                            .background(secondarySurface, in: RoundedRectangle(cornerRadius: 7))
                            .overlay {
                                RoundedRectangle(cornerRadius: 7).strokeBorder(hairline)
                            }
                    }
                    .buttonStyle(KeyboardPressStyle())
                    .accessibilityLabel("切换键盘")
                }

                Button(action: onSpace) {
                    Text("space")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.primary)
                        .frame(maxWidth: .infinity, minHeight: keyHeight)
                        .background(primarySurface, in: RoundedRectangle(cornerRadius: 7))
                        .overlay {
                            RoundedRectangle(cornerRadius: 7).strokeBorder(hairline)
                        }
                }
                .buttonStyle(KeyboardPressStyle())
                .accessibilityLabel("空格")

                Button(action: onReturn) {
                    Text("换行")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(micForeground)
                        .frame(width: 66, height: keyHeight)
                        .background(micFill, in: RoundedRectangle(cornerRadius: 7))
                }
                .buttonStyle(KeyboardPressStyle())
                .accessibilityLabel("换行")
            }
        }
    }

    private func keyRow(_ keys: [String], height: CGFloat) -> some View {
        HStack(spacing: 5) {
            ForEach(keys, id: \.self) { rawKey in
                let label = (!showNumbers && (isShifted || isCapsLocked)) ? rawKey.uppercased() : rawKey
                Button {
                    onInsertText(label)
                    if isShifted && !isCapsLocked {
                        isShifted = false
                    }
                } label: {
                    Text(label)
                        .font(.system(size: 18, weight: .regular))
                        .foregroundStyle(.primary)
                        .frame(maxWidth: .infinity, minHeight: height)
                        .background(primarySurface, in: RoundedRectangle(cornerRadius: 7))
                        .overlay {
                            RoundedRectangle(cornerRadius: 7).strokeBorder(hairline)
                        }
                }
                .buttonStyle(KeyboardPressStyle(highlight: accent))
                .accessibilityLabel(label)
            }
        }
    }

    private func handleShiftTap() {
        let now = Date()
        if now.timeIntervalSince(lastShiftTap) < 0.35 {
            isCapsLocked.toggle()
            isShifted = isCapsLocked
        } else if isCapsLocked {
            isCapsLocked = false
            isShifted = false
        } else {
            isShifted.toggle()
        }
        lastShiftTap = now
    }
}
