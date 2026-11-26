// Bloco 8, P1: descritores que um fluxo FSEvents ocupa, com e sem kFSEventStreamCreateFlagWatchRoot.
// Uso: fsevents-watchroot <pasta> [w]   (com "w", liga WatchRoot). Código descartável.
#include <CoreServices/CoreServices.h>
#include <libproc.h>
#include <stdio.h>
#include <unistd.h>
static void cb(ConstFSEventStreamRef s, void *i, size_t n, void *p, const FSEventStreamEventFlags f[], const FSEventStreamEventId d[]) {}
static int cnt(void){ struct proc_fdinfo b[4096]; return proc_pidinfo(getpid(),PROC_PIDLISTFDS,0,b,sizeof b)/PROC_PIDLISTFD_SIZE; }
int main(int c, char **v){
  FSEventStreamCreateFlags fl = kFSEventStreamCreateFlagFileEvents|kFSEventStreamCreateFlagNoDefer;
  if (c>2) fl |= kFSEventStreamCreateFlagWatchRoot;
  CFStringRef p = CFStringCreateWithCString(NULL, v[1], kCFStringEncodingUTF8);
  CFArrayRef a = CFArrayCreate(NULL,(const void**)&p,1,&kCFTypeArrayCallBacks);
  int b=cnt();
  FSEventStreamRef s = FSEventStreamCreate(NULL,cb,NULL,a,kFSEventStreamEventIdSinceNow,0.05,fl);
  FSEventStreamSetDispatchQueue(s, dispatch_queue_create("q",NULL)); FSEventStreamStart(s); usleep(300000);
  printf("%s watchroot=%d antes=%d durante=%d\n", v[1], c>2, b, cnt());
  return 0; }
