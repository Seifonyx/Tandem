#import <Foundation/Foundation.h>

/// Starts writing down what this app offers for a widget, in `folder`, for as long as that has an app.json that names this
/// container. Tandem takes the folder away for an app that may not be in a widget.
void TDWidgetFeedStart(NSString *folder, NSString *container, BOOL playsSound);
