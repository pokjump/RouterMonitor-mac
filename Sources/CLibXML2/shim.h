#ifndef CLIBXML2_SHIM_H
#define CLIBXML2_SHIM_H

#include <libxml/HTMLparser.h>
#include <libxml/HTMLtree.h>
#include <libxml/xpath.h>
#include <libxml/xmlstring.h>

static inline void rm_xmlFree(void *ptr) {
    if (ptr != NULL) {
        xmlFree(ptr);
    }
}

#endif
