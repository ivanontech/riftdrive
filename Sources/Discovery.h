#pragma once
#include <sys/stat.h>
// Resolve aliases before counting distinct verified installations. Never search PATH.
template<class Probe> static NSString *discover(NSString *home,NSString *choice,Probe probe,NSString **why){
    NSArray *paths=@[[home stringByAppendingPathComponent:@".local/bin/claude"],@"/opt/homebrew/bin/claude",@"/usr/local/bin/claude"];
    if(choice.length){
        if(![choice hasPrefix:@"/"] || ![choice.lastPathComponent isEqual:@"claude"] || [choice.pathComponents containsObject:@".."] || [choice rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location!=NSNotFound){
            *why=@"Enter an absolute local path ending in /claude, or leave blank for automatic detection.";return nil;
        }
        paths=@[choice];
    }
    NSMutableOrderedSet *found=[NSMutableOrderedSet orderedSet]; bool rejected=false; NSMutableArray *valid=[NSMutableArray array];
    for(NSString *entry in paths){NSString *p=probe(entry,rejected);if(p.length){[found addObject:p];[valid addObject:entry];}}
    if(found.count>1){*why=@"Multiple signed installations. Enter one exact path under More, then press Connect:\n";*why=[*why stringByAppendingString:[valid componentsJoinedByString:@"\n"]];return nil;}
    if(!found.count){*why=rejected?@"Executable or Anthropic signature rejected. Choose an official native Claude Code executable and press Connect again.":@"Claude Code not found. Use Anthropic’s native installer or Homebrew cask separately, then press Connect again. Custom install? Enter its full /claude path under More.";return nil;}
    *why=nil;return found.firstObject;
}
#ifndef FIXTURE_ONLY
static NSString *locateClient(NSString *choice,NSString **why){
    return discover(NSHomeDirectory(),choice,[](NSString *entry,bool &rejected)->NSString *{
        char *raw=realpath(entry.fileSystemRepresentation,nullptr);
        if(!raw){if(errno!=ENOENT)rejected=true;return nil;}
        struct stat s={};bool usable=stat(raw,&s)==0 && S_ISREG(s.st_mode) && access(raw,X_OK)==0;
        NSString *p=[NSFileManager.defaultManager stringWithFileSystemRepresentation:raw length:strlen(raw)];free(raw);
        if(!usable || !p.length || !fileVerified(p)){rejected=true;return nil;}
        return p;
    },why);
}
#endif
