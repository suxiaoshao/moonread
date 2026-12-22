#pragma once
#include <stdint.h>
typedef struct MoonreadUITicket MoonreadUITicket;

const MoonreadUITicket * _Nonnull moonread_ui_ticket(void);
void moonread_ui_stop(const MoonreadUITicket * _Nonnull ticket);
void moonread_ui_release(const MoonreadUITicket * _Nonnull ticket);
char * _Nonnull moonread_ui_evaluate(const char * _Nonnull source, const char * _Nonnull input,
                                    int32_t partial, const MoonreadUITicket * _Nonnull ticket);
void moonread_ui_free(char * _Nonnull result);
