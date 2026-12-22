#import <Foundation/Foundation.h>
#ifdef __cplusplus
extern "C" {
#endif
// Starts answering Steam's web helper connection; the handler gets every message (command, browser, protobuf body).
bool html_host_start(void *chromehtml, void (^handler)(int cmd, uint32_t browser, NSData *body));
void html_host_send(int cmd, uint32_t browser, NSData *body);
#ifdef __cplusplus
}
#endif
