#pragma once
#import "network/sftp.hpp"

void showSFTP(SPSFTP *session);
void refreshServerWindows(NSArray<SPChange *> *changes);
void updateServerTransfers();
void reviewUpload(SPServerTransfer *upload);
