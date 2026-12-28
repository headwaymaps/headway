#!/bin/bash -x

# rm -fr data/
dagger -m core api call engine local-cache prune

