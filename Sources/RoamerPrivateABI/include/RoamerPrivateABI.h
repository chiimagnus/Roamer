#ifndef ROAMER_PRIVATE_ABI_H
#define ROAMER_PRIVATE_ABI_H

#include <stdbool.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

void *RoamerBuildPalomaPose(
    void *builder,
    uint32_t eventKind,
    float positionX,
    float positionY,
    float positionZ,
    float quaternionX,
    float quaternionY,
    float quaternionZ,
    float quaternionW
);

void *RoamerBuildPalomaCollection(
    void *builder,
    uint32_t eventKind,
    float originX,
    float originY,
    float originZ,
    float directionX,
    float directionY,
    float directionZ,
    bool pinchingLeft,
    float leftHandX,
    float leftHandY,
    float leftHandZ,
    bool pinchingRight,
    float rightHandX,
    float rightHandY,
    float rightHandZ,
    float handQuaternionX,
    float handQuaternionY,
    float handQuaternionZ,
    float handQuaternionW
);

#ifdef __cplusplus
}
#endif

#endif
