#import <UIKit/UIKit.h>

// 系统把 documentIdentifier 声明为非空，但换焦点时代理可能暂时返回 nil。
// 在 Objective-C 边界按可空值读取，避免 Swift 先把 nil 强制桥接为 UUID。
static inline NSUUID * _Nullable NBKeyboardDocumentID(id<UITextDocumentProxy> _Nonnull proxy) {
    NSUUID *identifier = proxy.documentIdentifier;
    return [identifier isKindOfClass:NSUUID.class] ? identifier : nil;
}
