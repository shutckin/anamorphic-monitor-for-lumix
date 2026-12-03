import SwiftUI

// Кнопка фиксации ориентации в верхней строке. Зафиксировано — замок с поворотом, белая подложка;
// не зафиксировано — открытый замок, приглушённо. Следит только за фиксацией, а не за камерой.
struct MonitorOrientationLockButton: View {
    @ObservedObject var lock: OrientationLock

    var body: some View {
        Button(action: lock.toggle) {
            Image(systemName: lock.isLocked ? "lock.rotation" : "lock.open.rotation")
                .font(.body.weight(.medium))
                .foregroundStyle(lock.isLocked ? Color.black : Color.white.opacity(0.9))
                .frame(width: 34, height: 34)
                .background(Circle().fill(lock.isLocked ? Color.white : Color.clear))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .sensoryFeedback(.selection, trigger: lock.isLocked)
        .accessibilityLabel(lock.isLocked ? String(localized: "Снять фиксацию ориентации") : String(localized: "Зафиксировать ориентацию экрана"))
        .accessibilityAddTraits(lock.isLocked ? .isSelected : [])
    }
}
