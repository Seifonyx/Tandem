#import <Foundation/Foundation.h>

/// The folder of the updater to open. `inside` is the one Tandem came with, `home` the updater's own container.
NSString *TDUpdaterPath(NSString *inside, NSString *home);
/// True when the last call gave a copy from outside Tandem.
BOOL TDUpdaterIsCopy(void);
