#import <Foundation/Foundation.h>
#include "VoxtypeBridge.h"
#include <string.h>

bool vt_try_objc(void (^block)(void), char *err_buf, int32_t err_buf_len) {
    @try {
        if (block) {
            block();
        }
        return true;
    } @catch (NSException *exception) {
        if (err_buf && err_buf_len > 0) {
            NSString *msg = [NSString stringWithFormat:@"%@: %@",
                             exception.name ?: @"NSException",
                             exception.reason ?: @"unknown"];
            strncpy(err_buf, [msg UTF8String], (size_t)(err_buf_len - 1));
            err_buf[err_buf_len - 1] = '\0';
        }
        return false;
    }
}
