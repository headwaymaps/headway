import { RouteRecordRaw } from 'vue-router';
import PlaceKind from 'src/models/PlaceKind';

const routes: RouteRecordRaw[] = [
  {
    path: '/',
    component: () => import('layouts/MainLayout.vue'),
    props: {
      appClass: 'front-page',
    },
    children: [
      {
        path: '/',
        component: () => import('pages/BaseMapPage.vue'),
      },
    ],
  },
  {
    path: '/place/:placeId',
    component: () => import('layouts/MainLayout.vue'),
    children: [
      {
        name: 'place',
        path: '/place/:placeId',
        props: true,
        component: () => import('pages/PlacePage.vue'),
      },
    ],
  },
  {
    path: '/search/:searchText',
    component: () => import('layouts/MainLayout.vue'),
    children: [
      {
        name: 'search',
        path: '/search/:searchText',
        props: true,
        component: () => import('pages/SearchPage.vue'),
      },
    ],
  },
  {
    path: '/nearby',
    component: () => import('layouts/MainLayout.vue'),
    props: {
      appClass: 'front-page',
    },
    children: [
      {
        name: 'nearby',
        path: `/nearby/:kindId(${PlaceKind.all.map((kind) => kind.id).join('|')})`,
        props: (route) => ({
          kind: PlaceKind.withId(route.params.kindId as string),
        }),
        component: () => import('pages/NearbyPage.vue'),
      },
    ],
  },
  {
    path: '/directions/:mode/:to',
    component: () => import('layouts/MainLayout.vue'),
    children: [
      {
        path: '/directions/:mode/:to',
        props: true,
        component: () => import('src/pages/AlternatesPage.vue'),
      },
    ],
  },
  {
    path: '/directions/:mode/:to/:from',
    component: () => import('layouts/MainLayout.vue'),
    children: [
      {
        name: 'alternates',
        path: '/directions/:mode/:to/:from',
        props: true,
        component: () => import('src/pages/AlternatesPage.vue'),
      },
    ],
  },
  {
    path: '/directions/:mode/:to/:from/:tripIdx',
    component: () => import('layouts/MainLayout.vue'),
    children: [
      {
        path: '/directions/:mode/:to/:from/:tripIdx',
        props: true,
        component: () => import('src/pages/StepsPage.vue'),
      },
    ],
  },

  {
    path: '/transit-zones',
    component: () => import('layouts/MainLayout.vue'),
    children: [
      {
        name: 'transit-zones',
        path: '/transit-zones',
        component: () => import('pages/TransitZonePage.vue'),
      },
    ],
  },

  {
    path: '/attributions',
    component: () => import('layouts/MainLayout.vue'),
    children: [
      {
        name: 'attributions',
        path: '/attributions',
        component: () => import('pages/AttributionsPage.vue'),
      },
    ],
  },

  ...(process.env.DEV
    ? [
        {
          path: '/dev',
          component: () => import('pages/DevPage.vue'),
        },
        {
          path: '/dev/shields',
          component: () => import('pages/ShieldQaPage.vue'),
        },
        {
          path: '/dev/places',
          component: () => import('pages/PlaceIconQaPage.vue'),
        },
        {
          path: '/dev/buildings',
          component: () => import('layouts/MainLayout.vue'),
          children: [
            {
              path: '/dev/buildings',
              component: () => import('pages/BuildingLightPage.vue'),
            },
          ],
        },
      ]
    : []),

  ...(process.env.HEADWAY_COMPARE_ROUTES === '1'
    ? [
        {
          path: '/compare-directions/:mode/:to',
          component: () => import('layouts/MainLayout.vue'),
          children: [
            {
              path: '/compare-directions/:mode/:to',
              props: true,
              component: () => import('pages/ComparePage.vue'),
            },
          ],
        },
        {
          path: '/compare-directions/:mode/:to/:from',
          component: () => import('layouts/MainLayout.vue'),
          children: [
            {
              path: '/compare-directions/:mode/:to/:from',
              props: true,
              component: () => import('pages/ComparePage.vue'),
            },
          ],
        },
      ]
    : []),

  // Always leave this as last one,
  // but you can also remove it
  {
    path: '/:catchAll(.*)*',
    component: () => import('pages/ErrorNotFound.vue'),
  },
];

export default routes;
