#import <Foundation/Foundation.h>

/// Starts writing down what this app offers for a widget, in `folder`, for as long as that has an app.json that names this
/// container. Tandem takes the folder away for an app that may not be in a widget.
/// NO when the app isn't in widgets, or when it closed within seconds of its last start: then this one goes without, so that
/// the helper can never keep an app from opening. The start after that has it again.
BOOL TDWidgetFeedMayStart(NSString *folder);

void TDWidgetFeedStart(NSString *folder, NSString *container, BOOL playsSound);
