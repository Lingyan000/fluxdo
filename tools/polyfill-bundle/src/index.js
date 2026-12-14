import './discourse-compat.js';

// 只覆盖论坛启动检测、用户模型、帖子流和集合工具实际调用的方法。
// 条件 require 由 esbuild 打包，未命中的分支不会初始化 core-js 或改写原型。
if (typeof globalThis === 'undefined') require('core-js/modules/es.global-this');
if (!String.prototype.replaceAll) require('core-js/modules/es.string.replace-all');
if (!Object.hasOwn) require('core-js/modules/es.object.has-own');
if (!Array.prototype.at) require('core-js/modules/es.array.at');
if (!String.prototype.at) require('core-js/modules/es.string.at-alternative');
if (!Array.prototype.toSorted) require('core-js/modules/es.array.to-sorted');
if (!Object.fromEntries) require('core-js/modules/es.object.from-entries');
if (!Array.prototype.flat) require('core-js/modules/es.array.flat');
if (!Array.prototype.flatMap) require('core-js/modules/es.array.flat-map');
