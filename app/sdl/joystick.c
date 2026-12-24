// SDL's joystick.c and the one function that Valve's own SDL has more.
#include "joystick/SDL_joystick.c"

bool SDL_TryLockJoysticks_REAL(void)
{
    if (!SDL_TryLockMutex(SDL_joystick_lock)) return false;
    ++SDL_joysticks_locked;
    return true;
}
